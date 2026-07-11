require "securerandom"

module RailsPulse
  class JobRunCollector
    class << self
      def track(active_job, adapter: detect_adapter)
        return yield unless tracking_enabled?
        return yield if ignore_job?(active_job)

        track_execution(active_job, adapter) { yield }
      end

      def should_ignore_job?(job)
        ignore_job?(job)
      end

      private

      def track_execution(active_job, adapter)
        previous_request_id = RequestStore.store[:rails_pulse_request_id]
        previous_operations = RequestStore.store[:rails_pulse_operations]
        previous_job_run_id = RequestStore.store[:rails_pulse_job_run_id]

        start_time = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        occurred_at = Time.current
        run_id = active_job.job_id.presence || SecureRandom.uuid
        final_status = nil
        duration = nil
        error_class = nil
        error_message = nil

        RequestStore.store[:rails_pulse_request_id] = nil
        # Client-side run id gates OperationSubscriber; resolved to FK in EventProcessor
        RequestStore.store[:rails_pulse_job_run_id] = run_id
        RequestStore.store[:rails_pulse_operations] = []

        yield

        duration = elapsed_time_ms(start_time)
        final_status = "success"
      rescue => error
        duration = elapsed_time_ms(start_time)
        final_status = failure_status_for(error)
        error_class = error.class.name
        error_message = error.message
        raise
      ensure
        begin
          enqueue_job_event(
            active_job: active_job,
            adapter: adapter,
            run_id: run_id,
            occurred_at: occurred_at,
            duration: duration,
            status: final_status || "failed",
            error_class: error_class,
            error_message: error_message
          )
        rescue => e
          RailsPulse.logger.error "Failed to persist job event: #{e.class} - #{e.message}"
        ensure
          RequestStore.store[:rails_pulse_job_run_id] = previous_job_run_id
          RequestStore.store[:rails_pulse_operations] = previous_operations
          RequestStore.store[:rails_pulse_request_id] = previous_request_id
        end
      end

      def tracking_enabled?
        config = RailsPulse.configuration
        config.enabled && config.track_jobs
      end

      def ignore_job?(job)
        config = RailsPulse.configuration
        job_class = job_class_name(job)
        queue_name = job.queue_name

        return true if config.ignored_jobs&.include?(job_class)
        return true if config.ignored_queues&.include?(queue_name)
        return true if job_class.start_with?("RailsPulse::")

        false
      end

      def enqueue_job_event(active_job:, adapter:, run_id:, occurred_at:, duration:, status:, error_class:, error_message:)
        operations = RequestStore.store[:rails_pulse_operations] || []

        payload = {
          name: job_class_name(active_job),
          queue_name: active_job.queue_name,
          run_id: run_id,
          status: status,
          duration: duration,
          error_class: error_class,
          error_message: error_message,
          attempts: (active_job.respond_to?(:executions) ? active_job.executions : 0),
          occurred_at: occurred_at,
          enqueued_at: safe_timestamp(active_job.try(:enqueued_at)),
          arguments: serialized_arguments(active_job),
          adapter: adapter,
          operations: operations.map { |op| serialize_operation(op) }
        }

        with_recording_suppressed do
          RailsPulse::Event.create!(
            event_type: "job",
            status: "pending",
            occurred_at: occurred_at,
            payload: payload.to_json
          )
        end
      ensure
        RequestStore.store[:rails_pulse_operations] = nil
      end

      def serialize_operation(op)
        op = op.respond_to?(:to_h) ? op.to_h : op
        op = op.with_indifferent_access
        {
          operation_type: op[:operation_type],
          label: op[:label],
          actual_sql: op[:actual_sql],
          duration: op[:duration],
          codebase_location: op[:codebase_location],
          start_time: op[:start_time],
          occurred_at: op[:occurred_at],
          row_count: op[:row_count],
          cache_hit: op[:cache_hit],
          repeated_query_group: op[:repeated_query_group],
          repetition_count: op[:repetition_count]
        }
      end

      def serialized_arguments(active_job)
        return unless RailsPulse.configuration.capture_job_arguments

        Array(active_job.arguments).to_json
      rescue StandardError => e
        RailsPulse.logger.debug "Unable to serialize job arguments: #{e.class} - #{e.message}"
        nil
      end

      def failure_status_for(error)
        error.is_a?(StandardError) ? "failed" : "discarded"
      end

      def detect_adapter
        return "sidekiq" if defined?(::Sidekiq)
        return "solid_queue" if defined?(::SolidQueue)
        return "good_job" if defined?(::GoodJob)
        return "delayed_job" if defined?(::Delayed::Job)
        return "resque" if defined?(::Resque)
        return "que" if defined?(::Que)

        "active_job"
      end

      def elapsed_time_ms(start_time)
        return 0.0 unless start_time

        ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time) * 1000).round(2)
      end

      def safe_timestamp(value)
        case value
        when Time, ActiveSupport::TimeWithZone
          value
        when Integer
          Time.at(value)
        else
          nil
        end
      end

      def job_class_name(job)
        job.respond_to?(:class_name) ? job.class_name : job.class.name
      end

      def with_recording_suppressed
        previous = RequestStore.store[:skip_recording_rails_pulse_activity]
        RequestStore.store[:skip_recording_rails_pulse_activity] = true
        yield
      ensure
        RequestStore.store[:skip_recording_rails_pulse_activity] = previous
      end
    end
  end
end

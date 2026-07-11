require "digest"

module RailsPulse
  class EventProcessor
    def self.perform(batch_size: Event::BATCH_SIZE)
      new.perform(batch_size: batch_size)
    end

    def perform(batch_size: Event::BATCH_SIZE)
      previous = RequestStore.store[:skip_recording_rails_pulse_activity]
      RequestStore.store[:skip_recording_rails_pulse_activity] = true

      Event.requeue_retryable!
      events = Event.claim_batch(limit: batch_size)
      return 0 if events.empty?

      processed_ids = []
      events.each do |event|
        process_event(event)
        processed_ids << event.id
      rescue => e
        RailsPulse.logger.error "EventProcessor failed for event #{event.id}: #{e.class} - #{e.message}"
        event.mark_failed!("#{e.class}: #{e.message}")
      end

      Event.where(id: processed_ids).delete_all if processed_ids.any?
      processed_ids.size
    ensure
      RequestStore.store[:skip_recording_rails_pulse_activity] = previous
    end

    private

    def process_event(event)
      payload = event.parsed_payload

      case event.event_type
      when "request"
        process_request_event(payload)
      when "job"
        process_job_event(payload)
      else
        raise ArgumentError, "Unknown event_type: #{event.event_type}"
      end
    end

    def process_request_event(payload)
      route = upsert_route(payload[:method], payload[:path])
      request = insert_request(route, payload)
      insert_operations(
        operations: Array(payload[:operations]),
        request_id: request.id,
        job_run_id: nil
      )
    end

    def process_job_event(payload)
      job = upsert_job(payload[:name], payload[:queue_name])
      job_run = upsert_job_run(job, payload)
      insert_operations(
        operations: Array(payload[:operations]),
        request_id: nil,
        job_run_id: job_run.id
      )
    end

    def upsert_route(method, path)
      RailsPulse::Route.by_method_and_path(method, path)
    end

    def insert_request(route, payload)
      occurred_at = parse_time(payload[:occurred_at]) || Time.current
      now = Time.current

      rows = [ {
        route_id: route.id,
        duration: payload[:duration],
        status: payload[:status],
        is_error: payload[:is_error],
        request_uuid: payload[:request_uuid],
        controller_action: payload[:controller_action],
        occurred_at: occurred_at,
        response_size_bytes: payload[:response_size_bytes],
        created_at: now,
        updated_at: now
      } ]

      RailsPulse::Request.insert_all(rows)
      RailsPulse::Request.find_by!(request_uuid: payload[:request_uuid])
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      RailsPulse::Request.find_by!(request_uuid: payload[:request_uuid])
    end

    def upsert_job(name, queue_name)
      RailsPulse::Job.create_or_find_by!(name: name) do |job|
        job.queue_name = queue_name
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      RailsPulse::Job.find_by!(name: name)
    end

    def upsert_job_run(job, payload)
      run_id = payload[:run_id]
      attrs = {
        job: job,
        status: payload[:status],
        duration: payload[:duration],
        error_class: payload[:error_class],
        error_message: payload[:error_message],
        attempts: payload[:attempts] || 0,
        occurred_at: parse_time(payload[:occurred_at]) || Time.current,
        enqueued_at: parse_time(payload[:enqueued_at]),
        arguments: payload[:arguments],
        adapter: payload[:adapter]
      }

      job_run = RailsPulse::JobRun.create_or_find_by!(run_id: run_id) { |r| r.assign_attributes(attrs) }
      unless job_run.previously_new_record?
        job_run.assign_attributes(attrs)
        job_run.save!
      end
      job_run
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
      job_run = RailsPulse::JobRun.find_by!(run_id: run_id)
      job_run.update!(attrs.except(:job))
      job_run
    end

    def insert_operations(operations:, request_id:, job_run_id:)
      return if operations.empty?

      query_map = upsert_queries(operations)
      now = Time.current

      rows = operations.filter_map do |op|
        op = op.with_indifferent_access
        operation_type = op[:operation_type].to_s
        next if operation_type.blank?

        label, query_id, actual_sql = resolve_operation_fields(op, query_map)
        next if label.blank?

        {
          request_id: request_id,
          job_run_id: job_run_id,
          query_id: query_id,
          operation_type: operation_type,
          label: label.to_s.truncate(255),
          duration: op[:duration].to_f,
          codebase_location: op[:codebase_location],
          start_time: op[:start_time].to_f,
          occurred_at: parse_time(op[:occurred_at]) || now,
          row_count: op[:row_count],
          cache_hit: op[:cache_hit],
          actual_sql: actual_sql,
          repeated_query_group: op[:repeated_query_group],
          repetition_count: op[:repetition_count],
          created_at: now,
          updated_at: now
        }
      end

      RailsPulse::Operation.insert_all(rows) if rows.any?
    end

    def upsert_queries(operations)
      sql_ops = operations.select { |op| op.with_indifferent_access[:operation_type].to_s == "sql" }
      return {} if sql_ops.empty?

      hashes = {}
      sql_ops.each do |op|
        op = op.with_indifferent_access
        sql_source = op[:actual_sql].presence || op[:label].presence
        next unless sql_source

        normalized = RailsPulse::SqlQueryNormalizer.normalize(sql_source)
        hashed = Digest::MD5.hexdigest(normalized)
        hashes[hashed] = normalized
      end

      return {} if hashes.empty?

      hashes.each do |hashed, normalized|
        RailsPulse::Query.create_or_find_by(hashed_sql: hashed) do |q|
          q.normalized_sql = normalized
        end
      end

      RailsPulse::Query.where(hashed_sql: hashes.keys).pluck(:hashed_sql, :id).to_h
    end

    def resolve_operation_fields(op, query_map)
      if op[:operation_type].to_s == "sql"
        sql_source = op[:actual_sql].presence || op[:label].presence
        return [ nil, nil, nil ] unless sql_source

        normalized = RailsPulse::SqlQueryNormalizer.normalize(sql_source)
        hashed = Digest::MD5.hexdigest(normalized)
        [ normalized.truncate(255), query_map[hashed], sql_source ]
      else
        [ op[:label].presence || op[:operation_type], nil, op[:actual_sql] ]
      end
    end

    def parse_time(value)
      case value
      when Time, ActiveSupport::TimeWithZone, DateTime
        value
      when String
        Time.zone.parse(value)
      when Integer, Float
        Time.zone.at(value)
      else
        nil
      end
    rescue ArgumentError, TypeError
      nil
    end
  end
end

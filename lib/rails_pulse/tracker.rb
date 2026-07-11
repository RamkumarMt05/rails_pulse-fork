module RailsPulse
  module Tracker
    class << self
      def track_request(data)
        return if RequestStore.store[:skip_recording_rails_pulse_activity]

        perform_tracking(data)
      end

      def healthy?
        RailsPulse::ApplicationRecord.connection.execute("SELECT 1")
        true
      rescue
        false
      end

      private

      def perform_tracking(data)
        previous = RequestStore.store[:skip_recording_rails_pulse_activity]
        RequestStore.store[:skip_recording_rails_pulse_activity] = true

        begin
          # Serialize operations for JSON (Time → ISO8601, symbol keys → strings)
          payload = serialize_payload(data)

          RailsPulse::Event.create!(
            event_type: "request",
            status: "pending",
            occurred_at: data[:occurred_at] || Time.current,
            payload: payload.to_json
          )
        rescue => e
          RailsPulse.logger.error("Failed to persist tracking event: #{e.message}")
          RailsPulse.logger.error(e.backtrace.join("\n")) if RailsPulse.logger.debug?
          nil
        ensure
          RequestStore.store[:skip_recording_rails_pulse_activity] = previous
        end
      end

      def serialize_payload(data)
        {
          method: data[:method],
          path: data[:path],
          duration: data[:duration],
          status: data[:status],
          is_error: data[:is_error],
          request_uuid: data[:request_uuid],
          controller_action: data[:controller_action],
          occurred_at: data[:occurred_at],
          response_size_bytes: data[:response_size_bytes],
          operations: Array(data[:operations]).map { |op| serialize_operation(op) }
        }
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
    end
  end
end

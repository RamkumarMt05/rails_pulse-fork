module RailsPulse
  class Event < RailsPulse::ApplicationRecord
    self.table_name = "rails_pulse_events"

    EVENT_TYPES = %w[request job].freeze
    STATUSES = %w[pending processing failed].freeze
    BATCH_SIZE = 100
    MAX_ATTEMPTS = 3
    STALE_PROCESSING_AFTER = 10.minutes

    validates :event_type, presence: true, inclusion: { in: EVENT_TYPES }
    validates :status, presence: true, inclusion: { in: STATUSES }
    validates :occurred_at, presence: true
    validates :payload, presence: true

    scope :pending, -> { where(status: "pending") }
    scope :failed, -> { where(status: "failed") }
    scope :processing, -> { where(status: "processing") }

    def parsed_payload
      data = payload.is_a?(String) ? JSON.parse(payload) : payload
      data.with_indifferent_access
    rescue JSON::ParserError
      {}.with_indifferent_access
    end

    def self.requeue_retryable!
      failed.where("attempts < ?", MAX_ATTEMPTS).update_all(
        status: "pending",
        error_message: nil,
        updated_at: Time.current
      )

      processing.where("updated_at < ?", STALE_PROCESSING_AFTER.ago).update_all(
        status: "pending",
        updated_at: Time.current
      )
    end

    def self.claim_batch(limit: BATCH_SIZE)
      transaction do
        events = lock_pending(limit)
        return [] if events.empty?

        now = Time.current
        events.each do |event|
          event.update_columns(
            status: "processing",
            attempts: event.attempts + 1,
            updated_at: now
          )
        end
        events
      end
    end

    def mark_failed!(message)
      if attempts < MAX_ATTEMPTS
        update_columns(
          status: "pending",
          error_message: message.to_s.truncate(2000),
          updated_at: Time.current
        )
      else
        update_columns(
          status: "failed",
          error_message: message.to_s.truncate(2000),
          updated_at: Time.current
        )
      end
    end

    def self.lock_pending(limit)
      relation = pending.order(:id).limit(limit)

      adapter = connection.adapter_name.downcase
      if adapter.include?("postgres") || adapter.include?("mysql")
        relation.lock("FOR UPDATE SKIP LOCKED").to_a
      else
        relation.lock.to_a
      end
    end
    private_class_method :lock_pending
  end
end

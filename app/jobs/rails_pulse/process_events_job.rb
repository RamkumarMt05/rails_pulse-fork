module RailsPulse
  class ProcessEventsJob < ApplicationJob
    queue_as :rails_pulse

    # Drains all pending staging events. Intended to run on a recurring
    # schedule (e.g. Solid Queue config/recurring.yml every 5 minutes).
    def perform
      loop do
        break if RailsPulse::EventProcessor.perform.zero?
      end
    end
  end
end

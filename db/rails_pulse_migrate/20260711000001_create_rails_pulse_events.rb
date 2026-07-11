# Staging table for deferred request/job persistence
class CreateRailsPulseEvents < ActiveRecord::Migration[7.0]
  def up
    return if table_exists?(:rails_pulse_events)

    create_table :rails_pulse_events do |t|
      t.string :event_type, null: false, comment: "Event kind: request or job"
      t.string :status, null: false, default: "pending", comment: "Processing status: pending, processing, failed"
      t.datetime :occurred_at, null: false, comment: "When the request or job started"
      t.text :payload, null: false, comment: "JSON payload with request/job metadata and operations"
      t.text :error_message, comment: "Last processing error message"
      t.integer :attempts, null: false, default: 0, comment: "Number of processing attempts"
      t.timestamps
    end

    add_index :rails_pulse_events, [ :status, :id ], name: "index_rails_pulse_events_on_status_and_id"
    add_index :rails_pulse_events, :occurred_at, name: "index_rails_pulse_events_on_occurred_at"
  end

  def down
    drop_table :rails_pulse_events if table_exists?(:rails_pulse_events)
  end
end

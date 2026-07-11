<div align="center">
  <img src="app/assets/images/rails_pulse/rails-pulse-logo.png" alt="Rails Pulse" width="200" />
</div>

---

# Rails Pulse

**Self-hosted performance monitoring for Rails apps**

![Gem Version](https://img.shields.io/gem/v/rails_pulse)
![Rails Version](https://img.shields.io/badge/Rails-7.2%2B-blue)
![License](https://img.shields.io/badge/License-MIT-green)
![Ruby Version](https://img.shields.io/badge/Ruby-3.0%2B-red)

Rails Pulse is a Rails engine that monitors your app's performance from the inside. It tracks slow requests, N+1 queries, SQL performance, and background jobs. All data stays in your own database, no third-party cloud, no SaaS subscription, no data leaving your servers.

<table border="0">
  <tr border="0" style="border:0">
    <td border="0" style="border:0">
    <img src="app/assets/images/rails_pulse/dashboard.png" alt="Dashboard" width="400" /></td>
    <td style="border:0"><img src="app/assets/images/rails_pulse/request-show.png" alt="Request detail" width="400" /></td>
  </tr>
  <tr>
    <td style="border:0"><img src="app/assets/images/rails_pulse/query-show.png" alt="Query detail" width="400" /></td>
    <td style="border:0"><img src="app/assets/images/rails_pulse/route-show.png" alt="Route detail" width="400" /></td>
  </tr>
</table>

## Installation

Add to your Gemfile:

```ruby
gem 'rails_pulse'
```

Run the installer:

```bash
bundle install
rails generate rails_pulse:install
rails db:migrate
```

Mount the dashboard in `config/routes.rb`:

```ruby
Rails.application.routes.draw do
  mount RailsPulse::Engine => "/rails_pulse"
end
```

Schedule the background jobs. On Rails 8 with Solid Queue, add to `config/recurring.yml` (the installer does this for you):

```yaml
rails_pulse_process_events:
  class: RailsPulse::ProcessEventsJob
  queue: rails_pulse
  schedule: every 5 minutes

rails_pulse_summary:
  class: RailsPulse::SummaryJob
  queue: rails_pulse
  schedule: at 5 minutes past every hour

rails_pulse_cleanup:
  class: RailsPulse::CleanupJob
  queue: rails_pulse
  schedule: every day at 1am
```

Run a Solid Queue worker (`bin/jobs`) so those recurring tasks execute. Match `schedule` for `ProcessEventsJob` to `config.events_processing_interval` in your initializer (default: 5 minutes).

Without Solid Queue, schedule the same jobs in your cron/scheduler:

```ruby
RailsPulse::ProcessEventsJob.perform_later  # every 5 minutes
RailsPulse::SummaryJob.perform_later        # hourly
RailsPulse::CleanupJob.perform_later        # daily
```

Request and job metrics are staged in `rails_pulse_events` (one row per request/job). `ProcessEventsJob` normalizes them into Pulse tables on its recurring schedule — nothing is enqueued at the end of each request.

Your dashboard is now at `http://localhost:3000/rails_pulse`.

Full install guide: [railspulse.com/documentation/installation](https://railspulse.com/documentation/installation)

Separate database setup: [railspulse.com/documentation/database](https://railspulse.com/documentation/database)

## Configuration

Rails Pulse works out of the box with sensible defaults. To customise, edit `config/initializers/rails_pulse.rb`:

```ruby
RailsPulse.configure do |config|
  config.enabled = true

  config.request_thresholds = {
    slow: 700,
    very_slow: 2000,
    critical: 4000
  }

  config.track_jobs = true
  config.capture_job_arguments = false  # keep false to protect sensitive data

  config.full_retention_period = 30.days
end
```

Full configuration reference: [railspulse.com/documentation/advanced](https://railspulse.com/documentation/advanced)

## Authentication

Rails Pulse has no built-in authentication, you protect the dashboard using your app's existing auth. Add an `authentication_method` to the initializer:

```ruby
RailsPulse.configure do |config|
  config.authentication_enabled = true
  config.authentication_redirect_path = "/login"

  config.authentication_method = proc {
    unless user_signed_in? && current_user.admin?
      redirect_to main_app.root_path, alert: "Access denied"
    end
  }
end
```

Authentication guide: [railspulse.com/documentation/authentication](https://railspulse.com/documentation/authentication)

## Features

- **Request monitoring** — every request is timed and stored with its route, status, SQL count, and duration. Slow requests are flagged automatically based on thresholds you control.
- **Query analysis** — captures the queries behind each request, detects N+1 patterns, and tracks normalized SQL across requests so you can see which queries are hurting you in production, not just in development.
- **Job tracking** — monitors background job duration, queue wait time, and failure rates. Works with any Active Job adapter.
- **System health bar** — at-a-glance dashboard summary showing healthy, slow, and critical counts across your routes, queries, jobs, and storage. Lets you see the overall state of your app before drilling into specifics.
- **No data leaves your app** — everything is stored in your own database. No third-party cloud, no SaaS subscription, no outbound connections.
- **Low overhead** — each request/job writes one staging row to `rails_pulse_events`; `ProcessEventsJob` normalizes into Pulse tables on a recurring schedule. A thread-local flag skips recording Rails Pulse's own internal activity.

## Contributing

Bug reports and pull requests are welcome on [GitHub](https://github.com/railspulse/rails_pulse).

## License

Available as open source under the [MIT License](https://opensource.org/licenses/MIT).

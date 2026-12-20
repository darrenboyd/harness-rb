# frozen_string_literal: true

# The most recent jobs, one row each: when, what started it, how it ended, and a line per project.
class Components::JobList < Components::Base
  ORDER = %w[close update refresh attempt wait parked report held skip].freeze

  # One line for a project's turn: what went wrong, or how many candidates got each decision
  # (work the job decided on and never reached is counted apart), or failing both the last
  # thing said (why there was nothing to decide).
  # A visitor isn't told what went wrong or what was said: both can name the project's files.
  def self.summary(turn, visitor: false)
    return "failed#{": #{turn["error"].lines.first.to_s.strip}" unless visitor}" if turn["error"]

    counts = turn["decisions"].map { [ it["action"], it["reached"] == false ] }.tally
    return counts.sort_by { |(action, unreached), _| [ ORDER.index(action) || ORDER.size, unreached ? 1 : 0 ] }
                 .map { |(action, unreached), n| "#{n} #{action}#{" not reached" if unreached}" }.join(", ") if counts.any?

    visitor ? "nothing to decide" : turn["lines"].reverse.find(&:present?) || "nothing said"
  end

  def initialize(jobs)
    @jobs = jobs
  end

  def view_template
    section(class: "mb-8") do
      h2(class: "mb-2 text-sm font-semibold") { "Recent jobs" }
      table(class: "w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm") do
        tbody { @jobs.each { row(it) } }
      end
    end
  end

  private

  def row(job)
    tr(class: "border-b border-line align-top last:border-b-0") do
      td(class: "w-40 px-3 py-2") { private_link(job_path(job), "font-medium text-active-ink underline") { timestamp(job.started_at) } }
      td(class: "w-44 px-3 py-2 text-muted") { "started by #{job.started(person: !visitor?)}#{", dry" if job.dry}" }
      td(class: "w-32 px-3 py-2 text-muted") { ended(job) }
      td(class: "px-3 py-2 text-muted") do
        div(class: "text-alert-ink") { visitor? ? "It ended with a problem." : job.problem } if job.problem
        job.projects.each do |turn|
          div(class: turn["error"] ? "text-alert-ink" : nil) do
            span(class: "font-medium text-ink") { project_name(turn["name"]) }
            plain " #{self.class.summary(turn, visitor: visitor?)}"
          end
        end
      end
    end
  end

  def ended(job)
    case job.state
    when "finished" then plain "took #{(job.finished_at - job.started_at).round} s"
    when "running" then span(class: "rounded-md bg-active px-2 py-0.5 font-medium text-active-ink") { "running" }
    else span(class: "rounded-md bg-alert px-2 py-0.5 font-medium text-alert-ink") { "did not finish" }
    end
  end
end

# frozen_string_literal: true

# The dispatcher's page: what starts it, the limits it decides under, and what it decided for
# every finding in each project's latest turn, with the reason.
class Views::Dispatchers::Show < Views::Base
  CELL = "px-3 py-2"
  TABLE = "w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm"
  HEADING = "mb-2 text-sm font-semibold"
  # What each decision means, in the order a person wants to read them: what it does first.
  MEANS = {
    "close" => "Close a pull request, because main already has what it proposes",
    "update" => "Bring an open pull request's branch up to date: nothing main changed can affect it",
    "refresh" => "Do an open pull request's work again, on the main that has moved past it",
    "attempt" => "Give it to a worker now",
    "wait" => "Held back by a limit, for a later turn",
    "parked" => "Left for a person: a run tried it and failed",
    "report" => "Only reported: a person should do it",
    "held" => "Behind, and can't move yet",
    "skip" => "Already taken care of"
  }.freeze

  def initialize(turns:, limits:, job: nil, stopped: nil, jobs: [])
    @turns, @limits, @job, @stopped, @jobs = turns, limits, job, stopped, jobs
  end

  def view_template
    render Components::PartIntro.new(:dispatcher) do
      plain "One job at a time goes round the projects, and each gets a turn. In a turn it takes the detector's findings, the harness's pull requests " \
            "and what earlier runs tried, and decides what happens to each finding. The rules are plain code from the playbook: the same inputs give the same decisions. " \
            "Then it hands workers the work it chose, one piece at a time."
    end
    p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { "Stopped#{": #{@stopped}" unless visitor?}. A turn decides nothing and starts nothing until bin/rails harness:resume." } if @stopped

    starts
    limits
    @turns.each { |project, job, turn| decided(project, job, turn) }
    render Components::JobList.new(@jobs) if @jobs.any?
  end

  private

  def starts
    h2(class: HEADING) { "What starts it" }
    ul(class: "mb-8 max-w-3xl list-disc space-y-1 pl-5 text-sm text-muted") do
      li { "The schedule, once a day." }
      li { "A person merging or closing one of its pull requests: that project gets a turn, so its other pull requests catch up." }
      li { "The button on the home page." }
      li(class: "font-medium text-ink") { now }
    end
  end

  def now
    return plain("No job is queued or running now.") unless @job

    state, since = @job
    plain "A job is #{state} now, since "
    timestamp(since)
    plain "."
  end

  def limits
    h2(class: HEADING) { "The limits it decides under" }
    table(class: "#{TABLE} mb-2 max-w-3xl") do
      tbody do
        @limits.each do |name, value|
          tr(class: "border-b border-line last:border-b-0") do
            td(class: "#{CELL} text-muted") { name }
            td(class: "#{CELL} w-16 text-right font-medium") { value.to_s }
          end
        end
      end
    end
    p(class: "mb-8 text-sm text-muted") do
      plain "A run that may use a model must also fit in the "
      private_link(budgets_path, "underline") { "budgets" }
      plain "."
    end
  end

  def decided(project, job, turn)
    section(class: "mb-8") do
      h2(class: "mb-2 flex items-baseline gap-2 text-sm font-semibold") do
        plain "Decided for #{project_name(project)}"
        span(class: "font-normal text-muted") { job ? turn_facts(job, turn) : plain("no turn yet") }
      end
      next unless turn

      p(class: "mb-2 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { "The turn failed#{": #{turn["error"].lines.first.to_s.strip}" unless visitor?}" } if turn["error"]
      next p(class: "text-sm text-muted") { "Nothing was decided." } if turn["decisions"].empty?

      table(class: TABLE) do
        tbody { turn["decisions"].group_by { it["action"] }.sort_by { |action, _| MEANS.keys.index(action) || MEANS.size }.each { |action, group| rows(action, group) } }
      end
    end
  end

  def turn_facts(job, turn)
    private_link(job_path(job), "text-active-ink underline") { timestamp(Time.zone.parse(turn["started_at"])) }
    plain ", in a job started by #{job.started(person: !visitor?)}"
  end

  def rows(action, decisions)
    tr(class: "border-b border-line bg-canvas") do
      th(colspan: 2, class: "#{CELL} text-left text-xs font-medium text-muted") { "#{action} (#{decisions.size}): #{MEANS.fetch(action, "")}" }
    end
    decisions.each do |decision|
      tr(class: "border-b border-line align-top last:border-b-0") do
        td(class: "#{CELL} w-64 font-medium") { decision["gems"].join(" + ") }
        td(class: "#{CELL} text-muted") do
          plain decision["reason"]
          div(class: "text-alert-ink") { "Not reached: the job stopped, or used up its allowance for the project, first." } if decision["reached"] == false
        end
      end
    end
  end
end

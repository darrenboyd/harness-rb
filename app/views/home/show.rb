# frozen_string_literal: true

# The home page: what needs a person, then the map. Work passes the five parts from left to
# right, and each card leads to the page with that part's detail.
class Views::Home::Show < Views::Base
  include Phlex::Rails::Helpers::ButtonTo

  LIST = "mb-8 divide-y divide-line rounded-lg border border-line bg-surface text-sm"
  HEADING = "mb-2 text-sm font-semibold"

  def initialize(overview:, stopped: nil, job: nil, jobs: [], notice: nil, alert: nil)
    @overview, @stopped, @job, @jobs, @notice, @alert = overview, stopped, job, jobs, notice, alert
  end

  def view_template
    p(class: "mb-6 rounded-lg bg-notice px-3 py-2 text-sm text-notice-ink") { @notice } if @notice
    p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { @alert } if @alert
    if @stopped
      p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { "Stopped#{": #{@stopped}" unless visitor?}. No run will start and nothing will be pushed until bin/rails harness:resume." }
    end

    needs_you
    map
    render Components::JobList.new(@jobs) if @jobs.any?
  end

  private

  def needs_you
    h2(class: HEADING) { visitor? ? "Waiting for a person" : "Needs you" }
    return p(class: "mb-8 text-sm text-muted") { "Nothing. No pull request is waiting to be read, and no work is parked." } if nothing_needed?

    ul(class: LIST) do
      @overview.pulls.each { pull(it) }
      @overview.parked.each { parked(it) }
      reported if @overview.reported.positive?
    end
  end

  def nothing_needed? = @overview.pulls.empty? && @overview.parked.empty? && @overview.reported.zero?

  def pull(pull)
    li(class: "flex flex-wrap items-baseline gap-x-3 px-3 py-2") do
      span(class: "text-muted") { "Read" }
      private_link(pull.url, "font-medium text-active-ink underline") { "#{project_name(pull.project)} ##{pull.number}" }
      span(class: "font-medium") { pull.titles.join(", ") }
      span(class: "font-medium text-alert-ink") { "fixes an advisory" } if pull.advisory
      span(class: "text-muted") { [ ("tier #{pull.tier}" if pull.tier), ("CI #{pull.ci.tr("_", " ")}" if pull.ci) ].compact.join(" · ") }
    end
  end

  def parked(item)
    li(class: "flex flex-wrap items-baseline gap-x-3 px-3 py-2") do
      span(class: "text-muted") { "Parked" }
      a(href: work_item_path(item), class: "font-medium underline") { "#{project_name(item.project)}: #{item.title}" }
      span(class: "text-muted") { visitor? ? item.public_reason : item.reason }
      button_to "Try again", retry_work_item_path(item), class: "cursor-pointer rounded-md border border-line px-2 py-0.5 text-xs font-medium text-ink" unless visitor?
    end
  end

  def reported
    li(class: "px-3 py-2 text-muted") do
      a(href: work_path, class: "underline") { "#{@overview.reported} more" }
      plain " only reported: the harness won't try them, because their tier says a person should."
    end
  end

  def map
    div(class: "mb-2 flex items-center justify-between gap-4") do
      h2(class: "text-sm font-semibold") { "How work moves" }
      div(class: "flex items-center gap-2 text-sm text-muted") do
        plain "gem upgrades"
        start_job
      end
    end
    div(class: "mb-8 flex flex-col gap-2 lg:flex-row lg:items-stretch") do
      @overview.parts.each_with_index do |part, index|
        div(class: "hidden self-center text-muted lg:block", aria_hidden: "true") { "→" } unless index.zero?
        render Components::PartCard.new(part, href: href(part))
      end
    end
  end

  # Where each part's detail is today.
  def href(part)
    case part.key
    when :detector then detector_path
    when :dispatcher then dispatcher_path
    when :worker then worker_path
    when :gate then gate_path
    when :record then track_record_path
    end
  end

  # The button that starts the gem job, or what the job that's already there is doing.
  def start_job
    if @job
      state, since = @job
      span(class: "rounded-md bg-active px-2 py-1 font-medium text-active-ink") do
        plain "gem job #{state} "
        timestamp(since)
      end
    elsif !@stopped && !visitor?
      button_to "Run the gem job", jobs_path, class: "cursor-pointer rounded-md bg-ink px-3 py-1 font-medium text-surface"
    end
  end
end

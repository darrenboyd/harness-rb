# frozen_string_literal: true

# Every piece of work the harness knows about, grouped by state.
class Views::WorkItems::Index < Views::Base
  include Phlex::Rails::Helpers::ButtonTo

  def initialize(work_items:, last_detected_at:, stopped: nil, spend: nil, job: nil, jobs: [], notice: nil, alert: nil)
    @job, @jobs, @notice, @alert = job, jobs, notice, alert
    @spend = spend
    @stopped = stopped
    @work_items = work_items
    @last_detected_at = last_detected_at
  end

  def view_template
    page_header("Work") do
      if @spend
        a(href: budgets_path, class: "underline") { Kernel.format("$%.2f of $%.2f committed this month", @spend[:committed], @spend[:total]) }
        plain " · "
      end
      a(href: track_record_path, class: "underline") { "track record" }
      plain " · last detection "
      timestamp(@last_detected_at)
      start_job
    end

    p(class: "mb-6 rounded-lg bg-notice px-3 py-2 text-sm text-notice-ink") { @notice } if @notice
    p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { @alert } if @alert

    if @stopped
      p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { "Stopped: #{@stopped}. No run will start and nothing will be pushed until bin/rails harness:resume." }
    end

    if @work_items.empty?
      p(class: "mb-8 text-muted") { "Nothing detected yet. Run DRY=1 bin/rails harness:gems." }
    else
      WorkItem::STATES.each do |state|
        items = @work_items.select { it.state == state }
        state_section(state, items) if items.any?
      end
    end
    render Components::JobList.new(@jobs) if @jobs.any?
  end

  private

  # The button that starts the gem job, or what the job that's already there is doing.
  def start_job
    if @job
      state, since = @job
      span(class: "rounded-md bg-active px-2 py-1 font-medium text-active-ink") do
        plain "gem job #{state} "
        timestamp(since)
      end
    elsif !@stopped
      button_to "Run the gem job", jobs_path, class: "cursor-pointer rounded-md bg-ink px-3 py-1 font-medium text-surface"
    end
  end

  def state_section(state, items)
    section(class: "mb-8") do
      h2(class: "mb-2 flex items-center gap-2 text-sm font-semibold") do
        render Components::StateBadge.new(state)
        span(class: "text-muted") { items.size.to_s }
      end
      table(class: "w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm") do
        tbody { items.each { row(it) } }
      end
    end
  end

  def pull_request(item)
    return unless item.pull_number

    a(href: item.pull_url, class: "font-medium text-active-ink underline") { "##{item.pull_number}" }
    plain " behind main" if item.pull_behind.to_i.positive?
  end

  def last_run(item)
    run = item.runs.max_by(&:started_at) or return

    a(href: run_path(run), class: "font-medium text-active-ink underline") { "#{run.kind}: #{run.outcome&.tr("_", " ") || "running"}" }
    plain ", "
    timestamp(run.finished_at || run.started_at)
    div(class: run.ci_disagrees? ? "font-medium text-alert-ink" : "") { "CI #{run.ci_state.tr("_", " ")}" } if run.ci_state
  end

  # For work a run parked: ask for one more try. The next job takes it up.
  def try_again(item)
    return unless item.retriable?

    button_to "Try again", retry_work_item_path(item), form_class: "mt-1",
      class: "cursor-pointer rounded-md border border-line px-2 py-0.5 text-xs font-medium text-ink"
  end

  def row(item)
    tr(class: "border-b border-line last:border-b-0") do
      td(class: "w-16 px-3 py-2 text-muted") { item.project }
      td(class: "px-3 py-2 font-medium") { item.title }
      td(class: "w-16 px-3 py-2 text-muted") { item.tier ? "tier #{item.tier}" : "" }
      td(class: "px-3 py-2 text-muted") do
        plain item.reason
        try_again(item)
      end
      td(class: "w-40 px-3 py-2 text-muted") { pull_request(item) }
      td(class: "w-56 px-3 py-2 text-muted") { last_run(item) }
      td(class: "w-36 px-3 py-2 text-right text-muted") { timestamp(item.last_seen_at) }
    end
  end
end

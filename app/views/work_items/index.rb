# frozen_string_literal: true

# Every piece of work the harness knows about, grouped by state.
class Views::WorkItems::Index < Views::Base
  include Phlex::Rails::Helpers::ButtonTo

  def initialize(work_items:, last_detected_at:, notice: nil, alert: nil)
    @notice, @alert = notice, alert
    @work_items = work_items
    @last_detected_at = last_detected_at
  end

  def view_template
    page_header("Work") do
      plain "last detection "
      timestamp(@last_detected_at)
    end

    p(class: "mb-6 rounded-lg bg-notice px-3 py-2 text-sm text-notice-ink") { @notice } if @notice
    p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { @alert } if @alert

    if @work_items.empty?
      p(class: "mb-8 text-muted") { "Nothing detected yet. Run DRY=1 bin/rails harness:gems." }
    else
      WorkItem::STATES.each do |state|
        items = @work_items.select { it.state == state }
        state_section(state, items) if items.any?
      end
    end
  end

  private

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

    private_link(item.pull_url, "font-medium text-active-ink underline") { "##{item.pull_number}" }
    plain " behind main" if item.pull_behind.to_i.positive?
  end

  def last_run(item)
    run = item.runs.max_by(&:started_at) or return

    private_link(run_path(run), "font-medium text-active-ink underline") { "#{run.kind}: #{run.outcome&.tr("_", " ") || "running"}" }
    plain ", "
    timestamp(run.finished_at || run.started_at)
    div(class: run.ci_disagrees? ? "font-medium text-alert-ink" : "") { "CI #{run.ci_state.tr("_", " ")}" } if run.ci_state
  end

  # For work a run parked: ask for one more try. The next job takes it up.
  def try_again(item)
    return unless item.retriable? && !visitor?

    button_to "Try again", retry_work_item_path(item), form_class: "mt-1",
      class: "cursor-pointer rounded-md border border-line px-2 py-0.5 text-xs font-medium text-ink"
  end

  def row(item)
    tr(class: "border-b border-line last:border-b-0") do
      td(class: "w-16 px-3 py-2 text-muted") { project_name(item.project) }
      td(class: "px-3 py-2 font-medium") { a(href: work_item_path(item), class: "underline") { item.title } }
      td(class: "w-16 px-3 py-2 text-muted") { item.tier ? "tier #{item.tier}" : "" }
      td(class: "px-3 py-2 text-muted") do
        plain(visitor? ? item.public_reason : item.reason.to_s)
        try_again(item)
      end
      td(class: "w-40 px-3 py-2 text-muted") { pull_request(item) }
      td(class: "w-56 px-3 py-2 text-muted") { last_run(item) }
      td(class: "w-36 px-3 py-2 text-right text-muted") { timestamp(item.last_seen_at) }
    end
  end
end

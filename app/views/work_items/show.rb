# frozen_string_literal: true

# One piece of work's story: where it stands now, then what each part did about it, in order.
class Views::WorkItems::Show < Views::Base
  PARTS = { detector: "Detector", dispatcher: "Dispatcher", worker: "Worker", gate: "Gate", record: "Record", person: "A person" }.freeze
  LABEL = { person: "bg-notice text-notice-ink" }.freeze

  def initialize(item:, story:)
    @item, @story = item, story
  end

  def view_template
    page_header(@item.title) { a(href: work_path, class: "underline") { "all work" } }
    now
    h2(class: "mb-2 text-sm font-semibold") { "Its story" }
    ol(class: "divide-y divide-line rounded-lg border border-line bg-surface text-sm") { @story.entries.each { told(it) } }
  end

  private

  def now
    dl(class: "mb-8 grid grid-cols-[10rem_1fr] gap-x-4 gap-y-1 rounded-lg border border-line bg-surface p-4 text-sm") do
      fact("Now") { render Components::StateBadge.new(@item.state) }
      fact("Why") { plain((visitor? ? @item.public_reason : @item.reason).presence || "—") }
      fact("Project") { plain project_name(@item.project) }
      fact("Tier") { plain(@item.tier ? @item.tier.to_s : "—") }
      fact("Pull request") { pull_request }
      fact("Last found") { timestamp(@item.last_seen_at) }
    end
  end

  def pull_request
    return plain("none") unless @item.pull_number

    private_link(@item.pull_url, "font-medium text-active-ink underline") { "##{@item.pull_number}" }
    plain " #{@story.proposal.state}" if @story.proposal
  end

  def fact(name, &)
    dt(class: "text-muted") { name }
    dd(&)
  end

  def told(entry)
    li(class: "flex flex-wrap items-baseline gap-x-3 px-3 py-2") do
      span(class: "w-40 shrink-0 text-muted") { timestamp(entry.at) }
      span(class: "w-24 shrink-0 rounded-full px-2 py-0.5 text-center text-xs font-medium #{LABEL.fetch(entry.part, "bg-idle text-idle-ink")}") { PARTS.fetch(entry.part) }
      div(class: "min-w-0 flex-1") do
        span(class: "font-medium") { entry.what }
        again(entry) if entry.times > 1
        detail(entry)
        div(class: "text-muted") { entry.why } if entry.why
      end
    end
  end

  def again(entry)
    span(class: "text-muted") do
      plain ", and at the next #{entry.times - 1} #{entry.times == 2 ? "turn" : "turns"}, until "
      timestamp(entry.until_at)
    end
  end

  def detail(entry)
    return if visitor?

    if entry.run then a(href: run_path(entry.run), class: "ml-2 text-active-ink underline") { "the run" }
    elsif entry.job then a(href: job_path(entry.job), class: "ml-2 text-active-ink underline") { "the job" }
    end
  end
end

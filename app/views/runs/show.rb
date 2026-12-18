# frozen_string_literal: true

# The trace of one run: what it was, what happened in order, what the checks said, what it changed.
class Views::Runs::Show < Views::Base
  SOURCE_CLASSES = { "harness" => "bg-idle text-idle-ink", "agent" => "bg-alert text-alert-ink" }.freeze

  def initialize(run:)
    @run = run
  end

  def view_template
    page_header("#{@run.kind.capitalize} #{@run.record}") do
      a(href: work_path, class: "underline") { "all work" }
    end
    facts
    timeline
    return p(class: "text-muted") { "This run's files aren't on this machine." } unless @run.record_path&.directory?

    checks
    diff
  end

  private

  def facts
    dl(class: "mb-8 grid grid-cols-[10rem_1fr] gap-x-4 gap-y-1 rounded-lg border border-line bg-surface p-4 text-sm") do
      fact("Outcome") { @run.outcome ? plain(@run.outcome.tr("_", " ")) : plain("still running, lease until #{@run.lease_expires_at&.to_fs(:long)}") }
      fact("GitHub CI") { ci }
      fact("Work") { @run.work_items.each { |item| div { plain "#{item.title} (#{item.state.tr("_", " ")})" } } }
      fact("Project") { plain @run.project }
      fact("Started from") { plain(@run.base_commit ? "main at #{@run.base_commit[0, 7]}" : "—") }
      fact("Tier") { plain(@run.tier ? @run.tier.to_s : "—") }
      fact("Cost") { plain(@run.budget_usd.positive? ? Kernel.format("$%.4f of $%.2f allowed", @run.cost_usd, @run.budget_usd) : "$0, no model") }
      fact("Took") { plain(@run.finished_at ? "#{(@run.finished_at - @run.started_at).round} s" : "—") }
      fact("Started") { timestamp(@run.started_at) }
      fact("Model") { plain(@run.model ? [ @run.model, (@run.agent_version && "Claude Code #{@run.agent_version}") ].compact.join(", ") : "none") }
      fact("Instructions") { plain(@run.prompt_version || "none given") }
      fact("Rules") { plain(@run.policy_version || "—") }
      fact("Harness") { plain(@run.harness_commit ? @run.harness_commit.sub(/\A(\h{7})\h+/, '\1') : "—") }
    end
  end

  # What the project's own CI said. The checks further down are the worker's.
  def ci
    return plain(@run.finished_at ? "nothing was pushed, or it isn't known what was" : "—") unless @run.pushed_commit

    case @run.ci_state
    when nil then plain "not asked yet"
    when "not_allowed" then plain "the GitHub App may not read it"
    when "none" then plain "none ran, so nothing but the worker's own checks speaks for this"
    else plain @run.ci_state.capitalize
    end
    plain " on #{@run.pushed_commit[0, 7]}"
    p(class: "mt-1 rounded bg-alert px-2 py-1 text-alert-ink") { "The worker's checks passed and GitHub's didn't." } if @run.ci_disagrees?
    @run.ci_checks.each do |check|
      div(class: "text-muted") { link_if_web(check["url"]) { "#{check["name"]}: #{check["result"]}" } }
    end
  end

  # A CI service names its own page, so only a web address becomes a link.
  def link_if_web(url, &)
    url.to_s.start_with?("https://") ? a(href: url, class: "underline", &) : span(&)
  end

  def fact(name, &)
    dt(class: "text-muted") { name }
    dd(&)
  end

  def timeline
    heading("What happened")
    return p(class: "mb-8 text-sm text-muted") { "No events were recorded for this run." } if @run.events.empty?

    p(class: "mb-2 text-sm text-muted") do
      plain "Harness lines are what trusted code did and saw. Agent lines are what the agent did and said; what it says about its own work is a claim."
    end
    table(class: "mb-8 w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm") do
      tbody { @run.events.each { |event| event_row(event) } }
    end
  end

  def event_row(event)
    tr(class: "border-b border-line align-top last:border-b-0") do
      td(class: "w-10 px-3 py-2 text-right text-muted") { event.seq.to_s }
      td(class: "w-20 px-3 py-2 text-muted") { event.at.localtime.strftime("%H:%M:%S") }
      td(class: "w-20 px-3 py-2") { span(class: "rounded-full px-2 py-0.5 text-xs font-medium #{SOURCE_CLASSES.fetch(event.source)}") { event.source } }
      td(class: "w-28 px-3 py-2 text-muted") { event.kind.tr("_", " ") }
      td(class: "px-3 py-2 font-mono text-xs whitespace-pre-wrap break-words") { event.summary }
    end
  end

  def checks
    heading("Checks, run by the harness")
    @run.checks.each do |at, results|
      next if results.empty?

      div(class: "mb-4 rounded-lg border border-line bg-surface p-4 text-sm") do
        p(class: "mb-2 font-medium") { at == "before" ? "Before the change" : "After the change" }
        results.each do |name, result|
          details(class: "border-t border-line py-1 first:border-t-0") do
            summary(class: "cursor-pointer") { plain "#{result[:passed] ? "✅" : "❌"} #{name}" }
            pre(class: "mt-2 max-h-96 overflow-auto rounded bg-canvas p-3 text-xs") { result[:output] }
          end
        end
      end
    end
  end

  def diff
    heading("What it changed")
    text = @run.diff
    return p(class: "text-sm text-muted") { "Nothing." } if text.blank?

    pre(class: "max-h-96 overflow-auto rounded-lg border border-line bg-surface p-4 text-xs") { text }
  end

  def heading(text) = h2(class: "mb-2 text-sm font-semibold") { text }
end

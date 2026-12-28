# frozen_string_literal: true

# The worker's page: what a worker is allowed, what is running now, the three kinds of run and
# how runs have ended, and the latest runs. What became of a run's result is the gate's.
class Views::Workers::Show < Views::Base
  CELL = "px-3 py-2"
  TABLE = "w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm"
  HEADING = "mb-2 text-sm font-semibold"
  KINDS = {
    "attempt" => "The upgrade, made by a script. No model.",
    "refresh" => "An attempt done again, because main moved past its open pull request. No model.",
    "repair" => "A model fixing an attempt that broke a check."
  }.freeze
  # How a run can end, in the order the work goes: what the worker did, then what was made of it.
  OUTCOMES = {
    "proposed" => "It passed its checks and the gate, and a pull request was opened",
    "refreshed" => "It passed again on the new main, and the open pull request was replaced",
    "ready" => "It passed, but this run wasn't allowed to push",
    "not_moved" => "Bundler wouldn't move the gem",
    "broke" => "It broke a check, and wasn't repaired",
    "batch_broke" => "A batch broke a check, so its gems are tried one at a time",
    "repair_failed" => "A model tried to repair it, and the result couldn't be proposed",
    "refused" => "The gate refused what the worker produced",
    "refresh_failed" => "The work couldn't be done again on the new main",
    "base_broken" => "Main was already failing before anything changed",
    "over_budget" => "It broke a check, and there was no budget left for a repair",
    "timed_out" => "A step hit its time limit and was killed",
    "died" => "The process running it went away; its work was put back"
  }.freeze

  def initialize(live:, limits:, kinds:, spent:, outcomes:, runs:)
    @live, @limits, @kinds, @spent, @outcomes, @runs = live, limits, kinds, spent, outcomes, runs
  end

  def view_template
    render Components::PartIntro.new(:worker) do
      plain "Each run gets a new container on the worker machine and a fresh copy of the project, fetched with a token that can only read. " \
            "Its network has one way out, a proxy with a short list of hosts. It holds no key that can push, and a model's key only when the run is a repair. " \
            "What it reports is a claim: the gate checks the result before anything leaves."
    end

    now
    allowed
    kinds
    outcomes
    recent
  end

  private

  def now
    h2(class: HEADING) { "Now" }
    return p(class: "mb-8 text-sm text-muted") { "Idle. No run holds a project." } if @live.empty?

    ul(class: "mb-8 space-y-1 text-sm") do
      @live.each do |run|
        li do
          private_link(run_path(run), "font-medium text-active-ink underline") { "#{run.kind} #{run.record}" }
          plain " on #{project_name(run.project)}: #{titles(run)}, started "
          timestamp(run.started_at)
        end
      end
    end
  end

  def allowed
    h2(class: HEADING) { "What a run is allowed" }
    table(class: "#{TABLE} mb-2 max-w-3xl") do
      tbody do
        @limits.each { |step, limit| allowance("Longest one #{step} step may take, before it is killed from outside the container", "#{limit.to_i / 60} minutes") }
        allowance("Runs that may hold one project at a time", "1")
      end
    end
    p(class: "mb-8 text-sm text-muted") do
      plain "Only a repair may spend, up to the project's limit for one run and within the "
      private_link(budgets_path, "underline") { "budgets" }
      plain "."
    end
  end

  def allowance(name, value)
    tr(class: "border-b border-line last:border-b-0") do
      td(class: "#{CELL} text-muted") { name }
      td(class: "#{CELL} w-32 text-right font-medium") { value }
    end
  end

  def kinds
    h2(class: HEADING) { "The three kinds of run" }
    table(class: "#{TABLE} mb-8 max-w-3xl") do
      tbody do
        KINDS.each do |kind, means|
          tr(class: "border-b border-line last:border-b-0") do
            td(class: "#{CELL} w-24 font-medium") { kind }
            td(class: "#{CELL} text-muted") { means }
            td(class: "#{CELL} w-24 text-right font-medium") { @kinds.fetch(kind, 0).to_s }
            td(class: "#{CELL} w-24 text-right text-muted") { Kernel.format("$%.2f", @spent.fetch(kind, 0)) }
          end
        end
      end
    end
  end

  def outcomes
    h2(class: HEADING) { "How runs have ended" }
    return p(class: "mb-8 text-sm text-muted") { "No run has finished yet." } if @outcomes.empty?

    table(class: "#{TABLE} mb-8 max-w-3xl") do
      tbody do
        @outcomes.sort_by { |outcome, _| OUTCOMES.keys.index(outcome) || OUTCOMES.size }.each do |outcome, count|
          tr(class: "border-b border-line last:border-b-0") do
            td(class: "#{CELL} w-36 font-medium") { outcome.tr("_", " ") }
            td(class: "#{CELL} text-muted") { OUTCOMES.fetch(outcome, "") }
            td(class: "#{CELL} w-24 text-right font-medium") { count.to_s }
          end
        end
      end
    end
  end

  def recent
    h2(class: HEADING) { "Latest runs" }
    return p(class: "text-sm text-muted") { "No run yet." } if @runs.empty?

    table(class: TABLE) do
      tbody do
        @runs.each do |run|
          tr(class: "border-b border-line align-top last:border-b-0") do
            td(class: "#{CELL} w-40") { private_link(run_path(run), "font-medium text-active-ink underline") { timestamp(run.started_at) } }
            td(class: "#{CELL} w-20 text-muted") { project_name(run.project) }
            td(class: "#{CELL} w-20 text-muted") { run.kind }
            td(class: "#{CELL} font-medium") { titles(run) }
            td(class: "#{CELL} w-36 text-muted") { run.outcome&.tr("_", " ") || "running" }
            td(class: "#{CELL} w-20 text-right text-muted") { run.finished_at ? "#{(run.finished_at - run.started_at).round} s" : "—" }
            td(class: "#{CELL} w-48 text-right text-muted") { run.budget_usd.positive? ? Kernel.format("$%.2f, %s", run.cost_usd, run.model || "model not known") : "no model" }
          end
        end
      end
    end
  end

  def titles(run) = run.work_items.map(&:title).join(", ")
end

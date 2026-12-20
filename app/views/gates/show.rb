# frozen_string_literal: true

# The gate's page: what it asks before anything is pushed, its verdicts so far, whether GitHub's
# CI agreed with what it let through, the pull requests it has open, and its latest verdicts.
class Views::Gates::Show < Views::Base
  CELL = "px-3 py-2"
  TABLE = "w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm"
  HEADING = "mb-2 text-sm font-semibold"
  ASKS = [
    "Did the project's own checks run before and after the change, was main acceptable before, and does nothing fail after?",
    "Did only allowed files change, and no spec, CI or tooling file?",
    "Did the lockfile change only gem versions, with every gem that moved either planned or tied to a planned one, and none going backwards or past its target?",
    "For a repair: does the model's claim match its diff, and did it say it was done?",
    "What tier is the change that was actually made? The gate may raise the tier and never lowers it."
  ].freeze
  VERDICTS = {
    "proposed" => "Let through: a pull request was opened",
    "refreshed" => "Let through: the open pull request was replaced with work done again on the new main",
    "ready" => "Would be let through, but this run wasn't allowed to push",
    "refused" => "Refused: nothing was pushed, and the work waits for a person",
    "repair_failed" => "Refused after a model's repair: nothing was pushed"
  }.freeze
  CI = {
    "passed" => "CI passed: it agreed with the gate",
    "failed" => "CI failed: it disagreed with the gate, and a person should look",
    "inconclusive" => "CI gave no clear answer",
    "running" => "CI is still running",
    "none" => "The project has no CI on pull requests",
    "not_allowed" => "The harness isn't allowed to read CI there",
    nil => "Not read yet"
  }.freeze

  def initialize(verdicts:, tiers:, ci:, pulls:, runs:, untraced: 0)
    @verdicts, @tiers, @ci, @pulls, @runs, @untraced = verdicts, tiers, ci, pulls, runs, untraced
  end

  def view_template
    render Components::PartIntro.new(:gate) do
      plain "It reads what the worker left behind, from outside the container, and asks whether the change is the one that was planned and nothing else. " \
            "If everything holds, it rebuilds the change on a clean copy and pushes it, only ever to a harness/ branch, and opens the pull request: a draft from tier 2 up. " \
            "Code writes every word of it. This is the only part that holds a key that can push."
    end

    asks
    verdicts
    ci
    open_pulls
    recent
  end

  private

  def asks
    h2(class: HEADING) { "What it asks before anything is pushed" }
    ol(class: "mb-8 max-w-3xl list-decimal space-y-1 pl-5 text-sm text-muted") { ASKS.each { |ask| li { ask } } }
  end

  def verdicts
    h2(class: HEADING) { "Its verdicts so far" }
    return p(class: "mb-8 text-sm text-muted") { "No result has reached it yet." } if @verdicts.empty?

    table(class: "#{TABLE} mb-2 max-w-3xl") do
      tbody { VERDICTS.each { |outcome, means| counted(outcome.tr("_", " "), means, @verdicts[outcome]) if @verdicts[outcome] } }
    end
    p(class: "mb-8 text-sm text-muted") do
      plain "Let through, by tier: "
      plain @tiers.sort_by { |tier, _| tier || 9 }.map { |tier, count| "#{tier ? "tier #{tier}" : "tier not kept"} #{count}" }.join(", ")
      plain ". Tier 2 is opened as a draft."
    end
  end

  def ci
    h2(class: HEADING) { "Did GitHub's CI agree?" }
    p(class: "mb-2 max-w-3xl text-sm text-muted") { "The gate's checks are what the harness saw. CI on the pull request is the evidence that counts, and it is read back for everything pushed." }
    return p(class: "mb-8 text-sm text-muted") { "Nothing has been pushed yet." } if @ci.empty? && @untraced.zero?

    table(class: "#{TABLE} mb-8 max-w-3xl") do
      tbody do
        CI.each { |state, means| counted(nil, means, @ci[state], alert: state == "failed") if @ci[state] }
        counted(nil, "Not known: the run didn't note which commit it pushed, so its CI can't be read back", @untraced) if @untraced.positive?
      end
    end
  end

  def counted(name, means, count, alert: false)
    tr(class: "border-b border-line last:border-b-0") do
      td(class: "#{CELL} w-36 font-medium") { name } if name
      td(class: "#{CELL} #{alert ? "font-medium text-alert-ink" : "text-muted"}") { means }
      td(class: "#{CELL} w-24 text-right font-medium") { count.to_s }
    end
  end

  def open_pulls
    h2(class: HEADING) { "Open now" }
    return p(class: "mb-8 text-sm text-muted") { "It has no pull request open." } if @pulls.empty?

    table(class: "#{TABLE} mb-8") do
      tbody do
        @pulls.each do |pull|
          tr(class: "border-b border-line last:border-b-0") do
            td(class: "#{CELL} w-32") { private_link(pull.url, "font-medium text-active-ink underline") { "#{project_name(pull.project)} ##{pull.number}" } }
            td(class: "#{CELL} font-medium") do
              plain pull.titles.join(", ")
              span(class: "ml-2 text-alert-ink") { "fixes an advisory" } if pull.advisory
            end
            td(class: "#{CELL} w-20 text-muted") { pull.tier ? "tier #{pull.tier}" : "" }
            td(class: "#{CELL} w-40 text-muted") { pull.ci ? "CI #{pull.ci.tr("_", " ")}" : "CI not read yet" }
          end
        end
      end
    end
  end

  def ci_of(run)
    return "nothing pushed" unless GatesController::PUSHED.include?(run.outcome)
    return "CI not known" unless run.pushed_commit

    run.ci_state ? "CI #{run.ci_state.tr("_", " ")}" : "CI not read yet"
  end

  def recent
    h2(class: HEADING) { "Latest verdicts" }
    return p(class: "text-sm text-muted") { "None yet." } if @runs.empty?

    table(class: TABLE) do
      tbody do
        @runs.each do |run|
          tr(class: "border-b border-line align-top last:border-b-0") do
            td(class: "#{CELL} w-40") { private_link(run_path(run), "font-medium text-active-ink underline") { timestamp(run.finished_at) } }
            td(class: "#{CELL} w-20 text-muted") { project_name(run.project) }
            td(class: "#{CELL} font-medium") { run.work_items.map(&:title).join(", ") }
            td(class: "#{CELL} w-16 text-muted") { run.tier ? "tier #{run.tier}" : "" }
            td(class: "#{CELL} w-32 #{GatesController::REFUSED.include?(run.outcome) ? "font-medium text-alert-ink" : "text-muted"}") { run.outcome.tr("_", " ") }
            td(class: "#{CELL} w-40 #{run.ci_disagrees? ? "font-medium text-alert-ink" : "text-muted"}") { ci_of(run) }
          end
        end
      end
    end
  end
end

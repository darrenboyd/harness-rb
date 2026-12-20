# One piece of work's story, from found to finished: what each part did about it, in order.
#
# Nothing here is kept. The detector's findings are on the work itself, the dispatcher's
# decisions are on the jobs, the worker's and the gate's part is on the runs, and what became of
# the pull request is on the proposal. This puts them on one line of time.
class Story
  # One thing that happened: when, which part did it (or :person), what, and why. `run` and `job`
  # are where the detail is, when there is one. `times` is how often in a row it happened, and
  # `until_at` when it last did: a decision made again, unchanged, at every turn is told once.
  Entry = Data.define(:at, :part, :what, :why, :run, :job, :times, :until_at)

  DECIDED = {
    "attempt" => "chose it for a worker", "refresh" => "chose to do it again on the new main", "update" => "brought its pull request up to date with main",
    "close" => "closed its pull request", "wait" => "kept it back for a later turn", "parked" => "left it for a person",
    "report" => "reported it to a person", "held" => "found it couldn't move yet", "skip" => "left it alone"
  }.freeze
  IDLE = %w[wait parked report held skip].freeze # decisions to do nothing: told once however many turns repeat them
  OPENED = { "proposed" => "let it through and opened", "refreshed" => "let it through again and replaced" }.freeze
  REFUSED = { "refused" => "refused it: nothing was pushed", "repair_failed" => "refused the repair: nothing was pushed" }.freeze

  # A visitor's story names nobody, and leaves out what the gate said when it refused: that
  # can quote the project's files.
  def initialize(item, visitor: false)
    @item, @visitor = item, visitor
  end

  def entries = (found + decisions + runs + asked + ended).sort_by.with_index { |entry, index| [ entry.at, index ] }

  def proposal = @proposal ||= @item.pull_number && Proposal.find_by(project: @item.project, number: @item.pull_number)

  private

  def entry(at, part, what, why: nil, run: nil, job: nil, times: 1, until_at: nil) = Entry.new(at:, part:, what:, why:, run:, job:, times:, until_at:)

  def name = @item.facts["name"] || @item.key.split(":")[-2]

  def found = [ entry(@item.created_at, :detector, "found it", why: Array(@item.facts["tier_reasons"]).join("; ").presence) ]

  # When its story stopped: nothing decided about the gem after that is about this piece of work.
  def over_at
    return unless %w[merged abandoned].include?(@item.state)

    proposal&.merged_at || proposal&.closed_at || @item.updated_at
  end

  # What the dispatcher decided about it, turn by turn. The same decision to do nothing, for the
  # same reason, at turn after turn is one entry. The job that found it began before it was
  # found, so jobs count from when they ended, not when they began.
  def decisions
    jobs = JobRecord.where(dry: false, started_at: ..(over_at || Time.current)).where("COALESCE(finished_at, updated_at) >= ?", @item.created_at)
                    .where("projects @> ?", [ { name: @item.project } ].to_json).order(:started_at, :id)
    jobs.each_with_object([]) do |job, told|
      turn = job.projects.find { it["name"] == @item.project }
      decision = turn["decisions"].find { it["gems"].include?(name) } or next
      at = [ Time.zone.parse(turn["started_at"]), @item.created_at ].max # decided after it was found, in the turn that found it
      what = DECIDED.fetch(decision["action"], decision["action"])
      what += ", with #{(decision["gems"] - [ name ]).join(", ")}" if decision["gems"].many? && %w[attempt refresh update].include?(decision["action"])
      what += ", but the job stopped before reaching it" if decision["reached"] == false
      last = told.last
      if last && IDLE.include?(decision["action"]) && last.what == what && last.why == decision["reason"]
        told[-1] = last.with(times: last.times + 1, until_at: at)
      else
        told << entry(at, :dispatcher, what, why: decision["reason"], job:)
      end
    end
  end

  # Each run is the worker's, and what was made of its result is the gate's.
  def runs
    @item.runs.sort_by(&:started_at).flat_map do |run|
      worked = entry(run.started_at, :worker, "#{run.kind == "repair" ? "a model began a repair" : "began #{run.kind == "refresh" ? "a refresh" : "an attempt"}"} (#{run.record})", run:)
      next [ worked ] unless run.finished_at

      [ worked, verdict(run), ci(run) ].compact
    end
  end

  def verdict(run)
    tier = ("tier #{run.tier}" if run.tier)
    if OPENED.key?(run.outcome) then entry(run.finished_at, :gate, "#{OPENED.fetch(run.outcome)} ##{@item.pull_number || "its pull request"}", why: tier, run:)
    elsif run.outcome == "ready" then entry(run.finished_at, :gate, "would have let it through, but this run wasn't allowed to push", why: tier, run:)
    elsif REFUSED.key?(run.outcome) then entry(run.finished_at, :gate, REFUSED.fetch(run.outcome), why: (run.detail.to_s.lines.first&.strip unless @visitor), run:)
    else entry(run.finished_at, :worker, "ended: #{run.outcome.tr("_", " ")}", why: Views::Workers::Show::OUTCOMES[run.outcome], run:)
    end
  end

  def ci(run)
    return unless run.ci_state && run.ci_read_at

    entry(run.ci_read_at, :record, "read GitHub's CI: #{run.ci_state.tr("_", " ")}", why: (run.ci_failures.join(", ").presence if run.ci_disagrees? && !@visitor), run:)
  end

  def asked = @item.retries.map { entry(Time.zone.parse(it["at"]), :person, "#{(it["by"] unless @visitor) || "a person"} asked for another try") }

  def ended
    pull = proposal or return []

    told = []
    told << entry(pull.merged_at, :person, "merged ##{pull.number}", why: { true => "after editing it", false => "as the harness left it" }[pull.edited]) if pull.merged_at
    told << entry(pull.closed_at, pull.overtaken ? :record : :person, "##{pull.number} was closed without merging", why: ("main already had what it proposed" if pull.overtaken)) if pull.state == "closed" && pull.closed_at
    told << entry(pull.problem_at, :record, "recorded a problem", why: (pull.problem unless @visitor)) if pull.problem? && pull.problem_at
    told
  end
end

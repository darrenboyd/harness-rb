# The home page's numbers: what is waiting for a person, and what each of the five parts has
# lately done. The parts are the ones in guides/architecture.md, in the order work passes them.
# Nothing here is kept: it is all read from what the parts already record.
class Overview
  # One part of the map: what it is for, the one thing it must never do, and its latest news.
  # `seen` and `at` are a label and a time ("looked", 12 minutes ago), or nil when it has none.
  Part = Data.define(:key, :name, :does, :never, :facts, :seen, :at)
  # One open pull request waiting to be read, and the work it answers.
  Pull = Data.define(:project, :number, :url, :titles, :tier, :ci, :advisory)

  # What each part is for, and the one thing it must never do. The pages about a part say the same.
  PARTS = {
    detector: [ "Detector", "Finds work", "decide what happens to it" ],
    dispatcher: [ "Dispatcher", "Decides what happens next", "do the work itself" ],
    worker: [ "Worker", "Does the work in a sealed container", "hold a key that can push" ],
    gate: [ "Gate", "Checks the result and opens the pull request", "take the worker's word" ],
    record: [ "Record", "Shows what happened", "change anything on GitHub" ]
  }.freeze
  WEEK = 7.days

  def self.part(key, facts: [], seen: nil, at: nil)
    name, does, never = PARTS.fetch(key)
    Part.new(key:, name:, does:, never:, facts:, seen:, at:)
  end

  def initialize(now: Time.current)
    @now = now
  end

  def parts = [ detector, dispatcher, worker, gate, record ]

  # The harness's open pull requests: the thing it most often needs from a person.
  def pulls
    @pulls ||= WorkItem.where(state: "in_review").where.not(pull_number: nil).includes(:runs).order(:project, :pull_number, :key)
                       .group_by { [ it.project, it.pull_number ] }.map do |(project, number), items|
      last = items.flat_map(&:runs).max_by(&:started_at)
      Pull.new(project:, number:, url: items.first.pull_url, titles: items.map(&:title), tier: items.filter_map(&:tier).max, ci: last&.ci_state,
               advisory: items.any? { it.facts["advisories"].present? })
    end
  end

  # Work a run tried and couldn't finish, which waits until a person asks for another try.
  def parked = needing_a_person.select(&:retriable?)
  # Work the harness only reports, because its tier says a person should do it.
  def reported = needing_a_person.size - parked.size

  def latest_job = @latest_job ||= JobRecord.where(dry: false).recent.first
  def latest_run = @latest_run ||= Run.order(:started_at, :id).last

  private

  def needing_a_person = @needing_a_person ||= WorkItem.where(state: "needs_human").includes(:runs).order(:project, :key).to_a

  def detector
    self.class.part(:detector,
             facts: [ count(WorkItem.open.count, "piece") + " of work open", "in " + count(Project.count, "project") ],
             seen: "looked", at: WorkItem.maximum(:last_seen_at))
  end

  def dispatcher
    over = latest_job ? latest_job.projects.sum { |turn| turn["decisions"].count { it["action"] == "wait" } } : 0
    self.class.part(:dispatcher,
             facts: [ "#{WorkItem.where(state: "queued").count} waiting for a turn", "#{over} over a limit last turn" ],
             seen: "last turn", at: latest_job&.started_at)
  end

  def worker
    live = Run.live.order(:id).last
    runs = Run.finished
    self.class.part(:worker,
             facts: [ live ? "running: #{live.kind == "repair" ? "a repair" : "an #{live.kind}"}" : "idle",
                      "#{runs.where(kind: "repair").count} of #{count(runs.count, "run")} used a model",
                      format("$%.2f of $%.2f this month", Budget.committed(now: @now), Budget.total) ],
             seen: "last run", at: latest_run&.started_at)
  end

  def gate
    lately = Run.finished.where(finished_at: (@now - WEEK)..)
    opened = Run.finished.where(outcome: %w[proposed refreshed])
    self.class.part(:gate,
             facts: [ count(pulls.size, "pull request") + " open",
                      "#{lately.merge(opened).count} passed, #{lately.where(outcome: "refused").count} refused in 7 days" ],
             seen: "last pushed", at: opened.maximum(:finished_at))
  end

  def record
    row = TrackRecord.row("all", Proposal.all.to_a)
    self.class.part(:record,
             facts: [ "#{row.unchanged} of #{row.decided_known} merged unchanged", "#{row.problems} of #{row.merged} caused a problem" ],
             seen: "last merge", at: Proposal.maximum(:merged_at))
  end

  def count(number, word) = "#{number} #{number == 1 ? word : word.pluralize}"
end

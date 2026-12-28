require Rails.root.join("gate/ci")

# One try at one or more pieces of work: a script or an agent, started by the harness, on a
# fresh clone. The work item says where the work stands; its runs say how it got there.
#
#   kind     attempt  the upgrade made by a script, no model
#            repair   an agent fixing an attempt that broke a check
#            refresh  an attempt done again because main moved past the open pull request
#
#   outcome  proposed        a pull request was opened
#            refreshed       the open pull request was replaced with this run's work
#            ready           it could be proposed, but this run wasn't allowed to push
#            not_moved       bundler wouldn't move the gem
#            broke           it broke a check and wasn't repaired
#            batch_broke     a batch of routine upgrades broke a check: its gems are tried one at a time
#            repair_failed   an agent tried to repair it and the result couldn't be proposed
#            refused         the trusted side refused to propose what the run produced
#            refresh_failed  the work couldn't be done again on the new main
#            base_broken     main was already failing before anything changed
#            over_budget     it broke a check, and there was no budget left for an agent to repair it
#            timed_out       a step hit its wall-clock limit and was killed
#            died            the run's lease expired with nothing reported: the process running it is gone
#
# A run holds a lease on its project: a claim that lasts until a stated time and is renewed before
# each step. Only one run may hold a live lease on a project. A lock would be released by the
# process that took it; a lease also ends if that process never comes back. Each step has a hard
# time limit shorter than the lease, so a run still marked running after its lease has expired
# can only mean the process running it died, and Run.reconcile clears it away.
class Run < ApplicationRecord
  CI_STATES = %w[passed failed inconclusive running none not_allowed].freeze # see gate/ci.rb
  KINDS = %w[attempt repair refresh].freeze
  # What an outcome means for the work: where the item goes next.
  NEXT_STATE = {
    "proposed" => "in_review", "refreshed" => "in_review",
    "broke" => "needs_human", "repair_failed" => "needs_human", "refused" => "needs_human", "refresh_failed" => "needs_human",
    "timed_out" => "needs_human"
  }.freeze # anything else puts the item back where it was
  Busy = Class.new(StandardError)

  has_and_belongs_to_many :work_items
  has_many :events, -> { order(:seq) }, class_name: "RunEvent", dependent: :restrict_with_exception

  validates :kind, inclusion: { in: KINDS }
  validates :state, inclusion: { in: %w[running finished] }
  validates :ci_state, inclusion: { in: CI_STATES }, allow_nil: true
  validates :outcome, presence: true, if: -> { state == "finished" }

  scope :finished, -> { where(state: "finished") }
  scope :running, -> { where(state: "running") }
  scope :live, -> { running.where(lease_expires_at: Time.current..) }
  scope :awaiting_ci, ->(since) { finished.where.not(pushed_commit: nil).where(finished_at: since..).where("ci_state IS NULL OR ci_state IN ('running', 'not_allowed')").order(:id) }
  scope :dead, -> { running.where(lease_expires_at: ...Time.current) }

  # Start a run: the row exists, with its name and its lease, and its work shows as running,
  # before any container does. Raises Busy if another run holds the project, and Budget::Over if
  # the most it may spend (budget_usd; 0 for a run with no model) doesn't fit in what's left.
  def self.start(kind, work_items, lease:, was: "queued", budget_usd: 0)
    project = work_items.first.project
    transaction do
      # Locks, held only for this transaction, so two processes can't both see "nobody has it"
      # or both see "there's room for me".
      %W[harness:budget harness:#{project}].each { connection.execute("SELECT pg_advisory_xact_lock(hashtext(#{connection.quote(it)}))") }
      holder = live.find_by(project:)
      raise Busy, "#{holder.record} holds #{project} until #{holder.lease_expires_at.utc.iso8601}" if holder
      Budget.check!(Project.find_by!(name: project), budget_usd.to_d)

      now = Time.current
      record = "#{kind == "repair" ? "r" : "a"}#{now.localtime.strftime("%Y%m%d-%H%M%S")}"
      # The rules and the code are noted now, before anything runs. Only a repair is given instructions.
      create!(kind:, project:, record:, was:, budget_usd:, started_at: now, lease_expires_at: now + lease, work_items:,
              policy_version: Versions.policy, prompt_version: (Versions.prompt if kind == "repair"), harness_commit: Versions.commit).tap do |run|
        work_items.each { it.update!(state: "running") }
        run.log("started", "#{kind} of #{work_items.map(&:title).join(", ")}#{format(", allowed to spend $%.2f", budget_usd) if budget_usd.to_d.positive?}")
      end
    end
  end

  # GitHub's CI failed what the worker's checks passed: nothing is pushed unless they passed. One of
  # the two is wrong about the change, which is what most needs a person to look.
  def ci_disagrees? = ci_state == "failed"
  def ci_failures = ci_checks.select { HarnessCI::BAD.include?(it["result"]) }.map { it["name"] }

  # Keep the claim for as long as the next step is allowed to take.
  def renew(lease) = update!(lease_expires_at: Time.current + lease)

  # Finish it: record the outcome and what it left behind, and move its work on.
  def finish(outcome, detail: nil)
    transaction do
      import_agent_events
      update!(state: "finished", outcome:, detail:, finished_at: Time.current, **facts_from_record)
      work_items.each { it.update!(state: NEXT_STATE.fetch(outcome, was), reason: "#{outcome.tr("_", " ")} in #{record}") }
      log("finished", "#{outcome.tr("_", " ")}; #{work_items.map { "#{it.title} is now #{it.state.tr("_", " ")}" }.join(", ")}")
    end
  end

  # Append an event to the run's record. The lock keeps two writers from taking the same place.
  def log(kind, summary, source: "harness", data: {}, at: Time.current)
    with_lock { events.create!(seq: events.maximum(:seq).to_i + 1, source:, kind:, summary:, data:, at:) }
  end

  # Copy the agent's own event stream into the record, once, after the agent has stopped.
  def import_agent_events(at: Time.current)
    stream = record_path&.join("events.jsonl")
    return unless stream&.exist? && events.where(source: "agent").none?

    stream.each_line { |line| RunEvent.from_agent_line(line).each { log(it[:kind], it[:summary], source: "agent", data: it[:data], at:) } }
  end

  # The checks run before and after the change: { "before" => { "rspec" => { passed:, output: } } }
  def checks
    %w[before after].to_h do |at|
      [ at, Dir[record_path.join("gates-#{at}", "*.result").to_s].sort.to_h do |file|
        [ File.basename(file, ".result"), { passed: File.read(file).strip == "pass", output: File.read(file.sub(/\.result\z/, ".txt")).gsub(/\e\[[\d;]*m/, "") } ]
      end ]
    end
  end

  def diff = record_path.join("changes.diff").then { it.exist? ? it.read : nil }

  # Clear away runs whose lease expired while they were still marked running. Whatever they left
  # on the worker machine is removed, and their work goes back where it was, to be tried again
  # from a clean clone: nothing a dead run left half-done is trusted or resumed.
  def self.reconcile(cleanup:)
    dead.order(:id).map do |run|
      cleanup.(run.record)
      run.finish("died", detail: "lease expired at #{run.lease_expires_at.utc.iso8601} with the run still marked running")
      run
    end
  end

  # What earlier runs tried, in the shape the decision code reads: key => [{ outcome, at, run }], oldest first.
  # A person's request to try parked work again is part of that history, as the outcome "retry".
  def self.history(project)
    runs = finished.joins(:work_items).where(work_items: { project: }).order(:finished_at, :id)
                   .pluck("work_items.key", :outcome, :finished_at, :record, Arel.sql("(SELECT COUNT(*) FROM runs_work_items WHERE run_id = runs.id)"))
                   .map { |key, outcome, at, record, gems| [ key, { "outcome" => outcome, "at" => at.utc.iso8601, "run" => record || "-", "gems" => gems } ] }
    asked = WorkItem.where(project:).where("retries <> '[]'").pluck(:key, :retries)
                    .flat_map { |key, retries| retries.map { [ key, { "outcome" => "retry", "at" => it["at"], "run" => "-" } ] } }
    # Sorted by time, with a request after a run that ended in the same second: it was made about that run.
    (runs + asked).each_with_index.sort_by { |(_, entry), i| [ entry["at"], i ] }.map(&:first)
                  .group_by(&:first).transform_values { it.map(&:last) }
  end

  # Where runs leave their files. Tests get their own place, and a sample's files are in the code.
  def self.root
    return Rails.root.join("samples/runs") if Current.sample

    Rails.env.test? ? Rails.root.join("tmp/runs") : DataDir.path.join("runs")
  end
  def record_path = record && self.class.root.join(record)

  private

  # The base commit, tier, cost and model, read from the files the run left on disk. A run that was
  # allowed to spend and left no figure is counted as having spent all of it.
  def facts_from_record
    read = ->(name) { record_path&.join(name)&.then { it.exist? ? it.read : nil } }
    json = ->(name) { read.(name)&.then { JSON.parse(it) } }
    # The model is the one the agent said it was running, in the first event it emitted: what
    # ran, which is not necessarily what was asked for.
    init = read.("events.jsonl")&.lines&.first&.then { JSON.parse(it) rescue nil } || {}
    { base_commit: read.("base-commit")&.strip, pushed_commit: read.("pushed-commit")&.strip, tier: json.("guards.json")&.dig("tier"),
      cost_usd: json.("verdict.json")&.dig("cost_usd") || budget_usd,
      model: init["model"], agent_version: init["claude_code_version"] }
  end
end

# One piece of work: something a detector noticed should be done, for one project.
#
# The key is what makes it one piece of work however many times it is noticed:
# "shop:gem:puma:8.1.3" detected tomorrow is this same row, not a second one.
#
# The state says where it is between being noticed and being finished:
#
#   queued       noticed; nothing has been tried yet
#   running      a worker has it
#   in_review    a pull request is open for it
#   merged       done
#   needs_human  the harness can't or mustn't take it further
#   abandoned    no longer wanted: a newer version replaced it, a person closed its pull request, or
#                the harness did because main already had what it proposed
class WorkItem < ApplicationRecord
  STATES = %w[needs_human in_review running queued merged abandoned].freeze # the order a person wants to read them in
  OPEN_STATES = %w[queued running in_review needs_human].freeze

  has_and_belongs_to_many :runs

  validates :key, presence: true, uniqueness: true
  validates :project, :job_type, :title, presence: true
  validates :state, inclusion: { in: STATES }

  scope :open, -> { where(state: OPEN_STATES) }

  # Work a run parked for a person can be tried again. Work that was only ever reported to a
  # person (tier 3) can't: nothing was tried, so there is nothing to try again.
  def retriable? = state == "needs_human" && runs.any?

  # A person has looked and wants one more try. Nothing runs now: the request is added to the
  # work's history, where the decision code reads it after the run that failed, and the next job
  # takes the work up like any other, under every limit, check and guard. If it fails again it is
  # parked again. Returns false, changing nothing, for work that isn't parked by a run.
  def retry!(by: nil, now: Time.current)
    with_lock do
      next false unless retriable?

      update!(retries: retries + [ { "at" => now.utc.iso8601, "by" => by }.compact ], state: pull_behind ? "in_review" : "queued",
              reason: "#{by || "a person"} asked for another try on #{now.utc.strftime("%Y-%m-%d")}; was: #{reason}")
    end
  end

  # Why it is where it is, for a visitor: without the name of whoever asked for another try.
  def public_reason = retries.filter_map { it["by"] }.uniq.reduce(reason.to_s) { |text, by| text.gsub(by, "a person") }

  # What a pull request's fate means for the work it answers.
  PULL_STATES = { "open" => "in_review", "merged" => "merged", "closed" => "abandoned" }.freeze
  PULL_RANK = %w[merged open closed].freeze # when one piece of work has had several pull requests, the one that counts

  # Take in the harness's pull requests for one project, as read from GitHub (gate/pulls.rb).
  # GitHub is the truth about a proposal's fate: merged or closed always wins. An open pull
  # request means in review, except for work that is running or parked for a person: the pull
  # request being open doesn't make a failed refresh fine. Work a pull request answers that the
  # table has never seen (proposed before the table existed) is added. How far behind main an
  # open one is takes more asking (HarnessPulls.fetch): without it, what was known stays.
  def self.sync_pulls(project, pulls)
    by_key = {}
    pulls.sort_by { [ PULL_RANK.index(it[:state]), -it[:number] ] }.each { |pull| pull[:keys].each { by_key[it] ||= pull } }

    transaction do
      by_key.each do |key, pull|
        item = find_or_initialize_by(key:)
        item.assign_attributes(project:, job_type: "gem_upgrade", title: key.split(":").last(2).join(" → ")) if item.new_record?
        if pull[:state] == "closed"
          item.reason = pull[:closed_by_harness] ? "##{pull[:number]} was closed by the harness: #{pull[:closed_because] == "newer" ? "a newer version was out" : "main already had what it proposed"}" : "##{pull[:number]} was closed without merging"
        end
        item.state = PULL_STATES.fetch(pull[:state]) unless pull[:state] == "open" && %w[running needs_human].include?(item.state)
        item.update!(pull_number: pull[:number], pull_url: pull[:url],
                     pull_behind: pull[:state] == "open" ? pull.fetch(:behind) { item.pull_behind } : nil)
      end
      sync_moved_along(project, pulls, by_key.keys)
    end
    by_key.size
  end

  # Work nobody proposed by itself, because a pull request for something else does it too: bundler
  # had to move phlex-rails to move phlex. It is in review while that pull request is open and
  # merged with it, and if that comes to nothing it is queued again.
  def self.sync_moved_along(project, pulls, proposed)
    where(project:, state: %w[queued in_review]).where.not(key: proposed).each do |item|
      name, target = item.key.split(":").last(2)
      does = ->(pull) { pull[:moved_to].to_h[name]&.then { Gem::Version.new(it) >= Gem::Version.new(target) } }
      if (pull = pulls.find { it[:state] == "open" && does.(it) })
        item.update!(state: "in_review", reason: "##{pull[:number]} moves it too", pull_number: pull[:number], pull_url: pull[:url], pull_behind: pull.fetch(:behind) { item.pull_behind })
      elsif item.state == "in_review" && (pull = pulls.find { it[:number] == item.pull_number })
        next item.update!(state: "merged", pull_behind: nil) if pull[:state] == "merged" && does.(pull)
        item.update!(state: "queued", reason: "##{pull[:number]} was to move it too, and #{pull[:state] == "open" ? "no longer does" : "was closed without merging"}", pull_number: nil, pull_url: nil, pull_behind: nil)
      end
    end
  end

  # Take in a detector's findings for one project. Each candidate with something to move becomes a
  # work item, once. Work nobody has started that is no longer found is abandoned: the gem has
  # moved on. That means queued work, and work that was only ever reported to a person (tier 3).
  # Work a run parked for a person stays: its trouble doesn't go away because a newer version did.
  def self.import_detection(detection)
    project = detection.fetch("app")
    seen_at = Time.zone.parse(detection.fetch("detected_at"))
    candidates = detection.fetch("candidates").select { it["key"] }

    transaction do
      candidates.each do |c|
        item = find_or_initialize_by(key: c["key"])
        # Detection never moves existing work, or rewrites why it is where it is. But work that was
        # given up only because it was no longer detected is wanted again when it is.
        if item.new_record? || (item.state == "abandoned" && item.pull_number.nil?)
          item.state = c["tier"] == 3 ? "needs_human" : "queued"
          item.reason = Array(c["tier_reasons"]).join("; ")
        end
        item.update!(project:, job_type: "gem_upgrade", tier: c["tier"], facts: c, last_seen_at: seen_at,
                     title: "#{c["name"]} #{c["installed"]} → #{c["target"]}")
      end
      untouched = where(state: "queued").or(where(state: "needs_human").where.not(id: joins(:runs).select(:id)))
      where(project:, job_type: "gem_upgrade").merge(untouched).where.not(key: candidates.map { it["key"] })
        .update_all(state: "abandoned", reason: "no longer detected: the gem moved on, or a newer version replaced this one", updated_at: Time.current)
    end
    candidates.size
  end
end

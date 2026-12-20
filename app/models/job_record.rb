# What one job did: one pass over the projects, started by the schedule, the home page or a command.
#
# A run records one piece of work. A job may make no runs at all (nothing could move, everything
# was waiting, detection failed), and what it decided and why would then be nowhere but a log.
# This is the record of the job itself: when, what started it, and each project's turn, with
# what was said, what was decided for every candidate, and what went wrong.
#
# It is written as the job goes, so a job in progress can be read, and a job whose process was
# stopped leaves a record that never finishes.
class JobRecord < ApplicationRecord
  STARTED_BY = { "schedule" => "the schedule", "page" => "the home page", "command" => "a command", "github" => "a change on GitHub" }.freeze
  # Longer than any one step may take with nothing said: an unfinished record this quiet is not running.
  QUIET_LIMIT = GemJob::LIMITS.values.max + GemJob::LEASE_MARGIN
  MAX_LINES = 500 # of one project's turn
  WORK = %w[close update refresh attempt].freeze # the decisions that mean doing something

  validates :started_by, inclusion: { in: STARTED_BY.keys }

  scope :recent, -> { order(started_at: :desc, id: :desc) }

  def self.start(started_by:, person: nil, dry: false, now: Time.current)
    create!(started_by:, started_by_person: person, dry:, started_at: now, harness_commit: Versions.commit)
  end

  # When the last job that could do something began its turn at a project, if one ever has.
  def self.last_turn(project) = latest_turn(project)&.then { |_, turn| Time.zone.parse(turn.fetch("started_at")) }

  # That job and the project's turn in it: [ record, turn ].
  def self.latest_turn(project)
    record = where(dry: false).where("projects @> ?", [ { name: project } ].to_json).recent.first or return
    [ record, record.projects.find { it["name"] == project } ]
  end

  # "the home page (dana@example.com)"
  def started(person: true) = "#{STARTED_BY.fetch(started_by)}#{" (#{started_by_person})" if person && started_by_person}"

  def finish(problem: nil) = update!(finished_at: Time.current, problem:)

  # running, finished, or unfinished: its process stopped before it could say it was done.
  def state(now: Time.current)
    return "finished" if finished_at

    updated_at < now - QUIET_LIMIT ? "unfinished" : "running"
  end

  # Begin a project's turn. What comes back is written to like $stdout, and passes every line on to `out`.
  def turn(name, out: nil)
    update!(projects: projects + [ { "name" => name, "started_at" => Time.current.utc.iso8601, "lines" => [], "decisions" => [] } ])
    Turn.new(self, projects.size - 1, out)
  end

  # The runs made during this job. A project is worked by one job at a time, so the times say which.
  def runs
    Run.where(project: projects.map { it["name"] }, started_at: started_at..(finished_at || Time.current)).order(:id)
  end

  # One project's turn, being written.
  class Turn
    def initialize(record, index, out)
      @record, @index, @out = record, index, out
    end

    def puts(*lines)
      @out&.puts(*lines)
      said = lines.flatten.join("\n").lines(chomp: true)
      change do |turn|
        room = MAX_LINES - turn["lines"].size
        turn["lines"].concat(said.first(room)) if room.positive?
        turn["cut"] = true if said.size > [ room, 0 ].max
      end
      nil
    end

    # What was decided for each candidate, as the job returned it. Anything else was not a decision.
    # `worked` is the decisions the job started work on. A decision to do work that isn't among
    # them is marked as not reached, so the record doesn't pass a decision off as something done.
    # With no `worked` (a dry job, which only decides) nothing is marked.
    def decided(decisions, worked: nil)
      return unless decisions.is_a?(Array)

      change do |turn|
        turn["decisions"] = decisions.map do |decision|
          { "action" => decision.action.to_s, "gems" => decision.names, "reason" => decision.reason.to_s }.tap do
            it["reached"] = worked.include?(decision) if worked && WORK.include?(decision.action.to_s)
          end
        end
      end
    end

    def failed(message) = change { it["error"] = message }
    def finish = change { it["finished_at"] = Time.current.utc.iso8601 }

    private

    def change
      projects = @record.projects.deep_dup
      yield projects[@index]
      @record.update!(projects:)
    end
  end
end

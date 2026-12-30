require Rails.root.join("gate/github_app")
require Rails.root.join("gate/pulls")
require Rails.root.join("gate/track_record")

# How the harness's pull requests have turned out, as two rates:
#
#   unchanged   of those a person decided on, how many were merged as the harness left them
#   problems    of those merged, how many later had to be undone, or were said to cause a problem
#
# One closed when main already had what it proposed wasn't turned down, and counts in neither. What can be found without being told is a revert, or a gem main has
# at a lower version than it was merged at. A fix written some other way isn't found, which is why a
# person can say so on the page, and why the second rate is a least and not a measurement.
class TrackRecord
  # How long after merging to go on looking for a problem.
  WATCH = 90.days

  def initialize(app: nil) = @app = app

  # Bring every project's pull requests up to date. Returns what it found, as lines.
  def call(now: Time.current)
    Project.order(:name).flat_map do |project|
      read(project, now:)
    rescue StandardError => e # one project's trouble doesn't stop the next
      [ "#{project.name}: couldn't read its pull requests: #{e.message}" ]
    end
  end

  # One line of the table: how the pull requests of one kind turned out.
  Row = Data.define(:name, :merged, :unchanged, :edited, :unknown, :closed, :problems) do
    def decided = merged + closed
    # Those it is known for: a merge nobody can say was edited or not isn't counted either way.
    def decided_known = decided - unknown
  end

  def self.row(name, proposals)
    merged = proposals.select { it.state == "merged" }
    Row.new(name:, merged: merged.size, unchanged: merged.count { it.edited == false }, edited: merged.count(&:edited), unknown: merged.count { it.edited.nil? },
            closed: proposals.count { it.state == "closed" && !it.overtaken }, problems: merged.count(&:problem?))
  end

  # { "Everything" => [row], "By size" => [row, ...], ... }
  def self.tables(proposals)
    by = ->(names, &key) { proposals.group_by(&key).sort_by { |k, _| names.index(k) || names.size }.map { |k, group| row(k || "not known", group) } }
    { "Everything" => [ row("All pull requests", proposals) ],
      "By size of update" => by.(%w[patch minor major], &:size),
      "By tier" => by.((0..3).map { "tier #{it}" }) { it.tier && "tier #{it.tier}" },
      "By who made the change" => by.([ "a script", "a model, repairing it" ]) { { true => "a model, repairing it", false => "a script" }[it.by_model] },
      "By project" => by.([], &:project) }
  end

  private

  def app = @app ||= GithubApp.new

  def read(project, now:)
    owner, repo = project.owner, project.repo
    token = app.token_for(owner:, repo:, permissions: { pull_requests: "read", contents: "read" }).value
    get = ->(path) { app.request(:get, "/repos/#{owner}/#{repo}/#{path}", auth: token) }
    pulls = HarnessPulls.list(get, bot: @bot ||= app.bot_login)
    pulls.each { keep(project.name, it) }
    settle(project.name, pulls, get, now:)
    find_problems(project.name, pulls, get, "#{owner}/#{repo}", now:)
  end

  def keep(project, pull)
    Proposal.find_or_initialize_by(project:, number: pull[:number])
            .update!(pull.slice(:url, :title, :state, :tier, :size, :by_model, :opened_at, :merged_at, :closed_at))
  end

  # Once for each pull request, after it is merged or closed: how it ended doesn't change.
  def settle(project, pulls, get, now:)
    Proposal.where(project:, settled_at: nil).where.not(state: "open").each do |proposal|
      pull = pulls.find { it[:number] == proposal.number } or next
      if proposal.state == "merged" then proposal.edited = HarnessTrack.edited?(get, pull, bot: @bot ||= app.bot_login)
      else proposal.overtaken = pull[:closed_by_harness] || HarnessTrack.overtaken?(get, pull)
      end
      proposal.update!(settled_at: now)
    end
  end

  def find_problems(project, pulls, get, full_name, now:)
    watched = Proposal.merged.where(project:, problem_found_by: nil, merged_at: (now - WATCH)..).order(:number).to_a
    return [] if watched.empty?

    messages = HarnessTrack.messages(get, since: watched.map(&:merged_at).min.utc.iso8601)
    lockfile = HarnessTrack.lockfile(get)
    watched.filter_map do |proposal|
      pull = pulls.find { it[:number] == proposal.number } or next
      if (revert = HarnessTrack.reverted_by(pull, messages, repo: full_name)) then proposal.found_problem("reverted", "Reverted: #{revert}", at: now)
      elsif (back = HarnessTrack.moved_back(pull, lockfile)).any? then proposal.found_problem("moved_back", "Main now has #{back.join(" and ")}", at: now)
      else next
      end
      "#{project}: ##{proposal.number} #{proposal.title}: #{proposal.problem}"
    end
  end
end

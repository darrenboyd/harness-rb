require Rails.root.join("control/github_app")
require Rails.root.join("control/ci")
require Rails.root.join("control/pulls")

# Reads what each project's CI said about the commits the harness pushed, and keeps it on the run.
# CI takes minutes and a run is over as soon as it has pushed, so this is asked afterwards.
#
# The first finished answer is kept. Running CI again on GitHub doesn't change it: that a check
# failed once and then passed is worth knowing.
class CiResults
  # How long after a run to go on asking: CI that hasn't finished by then won't.
  WAIT = 7.days
  # CI can take a moment to appear, so "none" isn't final at once.
  APPEARS_WITHIN = 1.hour

  def initialize(app: nil) = @app = app

  # Returns what it found, as lines.
  def call(wait: WAIT, now: Time.current)
    Run.awaiting_ci(now - wait).group_by(&:project).flat_map do |name, runs|
      project = Project.find_by(name:) or next []
      read = HarnessCI.reader(app, owner: project.owner, repo: project.repo)
      runs.map { record(it, *read.(it.pushed_commit), now:) }
    rescue HarnessCI::NotAllowed => e
      Run.where(id: runs).update_all(ci_state: "not_allowed", ci_read_at: now)
      "#{name}: #{e.message}"
    rescue StandardError => e # one project's trouble doesn't stop the next
      "#{name}: couldn't read CI results: #{e.message}"
    end
  end

  # Older runs didn't note what they pushed. Each pull request names the run behind it and the
  # commit, so those can be filled in, but for one whose branch has since had main merged into it.
  def fill_in
    Project.order(:name).sum do |project|
      HarnessPulls.fetch(app, owner: project.owner, repo: project.repo).count do |pull|
        next if pull[:run].nil? || pull[:harness_head].nil? || pull[:brought_up_to_date]
        Run.where(project: project.name, record: pull[:run], pushed_commit: nil).update_all(pushed_commit: pull[:harness_head]).positive?
      end
    end
  end

  private

  def app = @app ||= GithubApp.new

  def record(run, state, checks, now:)
    state = "running" if state == "none" && run.finished_at > now - APPEARS_WITHIN
    run.update!(ci_state: state, ci_checks: checks, ci_read_at: now)
    "#{run.project}: CI #{state} for #{run.record}#{" (#{run.ci_failures.join(", ")}), though the worker's checks passed" if run.ci_disagrees?}"
  end
end

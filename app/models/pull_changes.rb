require Rails.root.join("gate/github_app")
require Rails.root.join("gate/pulls")

# What people have done with the harness's pull requests since it last looked.
#
# Merging one can leave the others behind main, and merging or closing one leaves room for another.
# Only the gem job can act on that, so this says which projects need one. GitHub could send this as
# it happens, but then GitHub would have to be able to reach the harness. Asking costs three
# small requests for each project.
#
# Nothing is kept about what was already noticed. A change is news if it came after the project's
# last job began, so one that comes while a job is running isn't lost.
class PullChanges
  # People merge several in a row. Wait until they have stopped, and do the rest once.
  SETTLE = 2.minutes

  def initialize(app: nil) = @app = app

  # Brings the Work page up to date, and returns { project name => what happened }.
  def call(now: Time.current)
    Project.order(:name).each_with_object({}) do |project, news|
      pulls = read(project)
      WorkItem.sync_pulls(project.name, pulls)
      changed = since_last_job(project.name, pulls)
      next if changed.empty? || changed.any? { at(it) > now - SETTLE }

      news[project.name] = changed.map { "##{it[:number]} was #{it[:state]}" }.to_sentence
    rescue StandardError => e # one project's trouble doesn't stop the next
      Rails.logger.warn("[pulls] #{project.name}: couldn't read its pull requests: #{e.message}")
    end
  end

  private

  def app = @app ||= GithubApp.new

  def read(project)
    owner, repo = project.owner, project.repo
    token = app.token_for(owner:, repo:, permissions: { pull_requests: "read" }).value
    HarnessPulls.list(->(path) { app.request(:get, "/repos/#{owner}/#{repo}/#{path}", auth: token) }, bot: @bot ||= app.bot_login)
  end

  # One the harness closed itself is its own doing. A project no job has worked yet waits for its first.
  def since_last_job(project, pulls)
    last = JobRecord.last_turn(project) or return []
    pulls.select { it[:state] != "open" && !it[:closed_by_harness] && at(it) > last }.sort_by { it[:number] }
  end

  def at(pull) = Time.zone.parse(pull[:merged_at] || pull[:closed_at])
end

# The dispatcher's page: what it decided for each project in that project's latest turn, what
# starts it, and the limits it decides under.
class DispatchersController < ApplicationController
  open_to_visitors :show

  def show
    turns = Project.order(:name).map { [ it.name, *JobRecord.latest_turn(it.name) ] }
    render Views::Dispatchers::Show.new(turns:, limits:, job: (GemUpgradesJob.current unless Current.sample), stopped: (KillSwitch.reason unless Current.sample), jobs: JobRecord.recent.limit(10).to_a)
  end

  private

  def limits
    { "Pull requests it keeps open for one project (a fix for an advisory is opened anyway)" => Decide::OPEN_PULLS_CAP,
      "Upgrades tried or redone for a project in one job" => GemUpgradesJob.setting(:upgrades_per_job),
      "Times a model may try to repair one upgrade" => GemUpgradesJob.setting(:repairs_per_upgrade),
      "Days before asking bundler again about a gem it wouldn't move" => Decide::RETRY_NOT_MOVED_AFTER / 86_400 }
  end
end

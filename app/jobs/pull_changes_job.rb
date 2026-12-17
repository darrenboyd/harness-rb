# Notices that a person merged or closed one of the harness's pull requests, and starts the gem job
# for that project (app/models/pull_changes.rb). One project at a time: another's news is still
# news the next time this runs. While a gem job is waiting or running it does nothing, and while the
# harness is stopped it only brings the Work page up to date.
class PullChangesJob < ApplicationJob
  def perform(*)
    return if GemUpgradesJob.current

    news = PullChanges.new.call
    return if news.empty? || KillSwitch.on?

    project, because = news.first
    Rails.logger.info("[pulls] #{project}: #{because}")
    GemUpgradesJob.perform_later(project:, because:)
  end
end

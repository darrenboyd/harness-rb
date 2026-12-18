# Starting the gem-upgrade job from the home page, and reading the record of one that ran.
#
# All this does is add the job to the queue. The process that serves pages holds no credential
# and can reach no worker; the job role picks the job up and does the work, as it does for the
# schedule. Nothing in the request is passed on: it is the scheduled job, started early, with the
# name of whoever is signed in so the record can say who asked.
class JobsController < ApplicationController
  def create
    if KillSwitch.on?
      redirect_to root_path, alert: "Stopped: #{KillSwitch.reason}. No job was started."
    elsif GemUpgradesJob.current
      redirect_to root_path, alert: "A job is already queued or running. No second one was started."
    else
      GemUpgradesJob.perform_later(by: Current.user.email_address)
      redirect_to root_path, notice: "The gem job is queued. Its runs appear here as they start."
    end
  end

  def show
    render Views::Jobs::Show.new(job: JobRecord.find(params[:id]))
  end
end

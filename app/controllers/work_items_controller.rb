class WorkItemsController < ApplicationController
  def index
    work_items = WorkItem.includes(:runs).order(:tier, :key).to_a
    render Views::WorkItems::Index.new(work_items:, last_detected_at: WorkItem.maximum(:last_seen_at), stopped: KillSwitch.reason,
      job: GemUpgradesJob.current, jobs: JobRecord.recent.limit(5).to_a, notice:, alert:,
      spend: { committed: Budget.committed, total: Budget.total })
  end

  # A person asks for parked work to be tried again. This only records the request: the next job
  # decides what to do with it. Nothing but the item's id is taken from the request.
  def retry
    item = WorkItem.find(params[:id])
    if item.retry!(by: Current.user.email_address)
      redirect_to root_path, notice: "#{item.title} will be tried again by the next job."
    else
      redirect_to root_path, alert: "#{item.title} isn't parked by a run, so there is nothing to try again."
    end
  end
end

class WorkItemsController < ApplicationController
  open_to_visitors :index, :show

  def index
    work_items = WorkItem.includes(:runs).order(:tier, :key).to_a
    render Views::WorkItems::Index.new(work_items:, last_detected_at: WorkItem.maximum(:last_seen_at), notice:, alert:)
  end

  # One piece of work's story, from found to finished.
  def show
    item = WorkItem.includes(:runs).find(params[:id])
    render Views::WorkItems::Show.new(item:, story: Story.new(item, visitor: Current.user.nil?))
  end

  # A person asks for parked work to be tried again. This only records the request: the next job
  # decides what to do with it. Nothing but the item's id is taken from the request.
  def retry
    item = WorkItem.find(params[:id])
    if item.retry!(by: Current.user.email_address)
      redirect_back_or_to root_path, notice: "#{item.title} will be tried again by the next job."
    else
      redirect_back_or_to root_path, alert: "#{item.title} isn't parked by a run, so there is nothing to try again."
    end
  end
end

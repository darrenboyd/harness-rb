# The worker's page: what a worker is allowed, what is running now, and what the runs so far
# were, how they ended and what they cost.
class WorkersController < ApplicationController
  RECENT = 25

  open_to_visitors :show

  def show
    finished = Run.finished
    render Views::Workers::Show.new(
      live: Run.live.includes(:work_items).order(:id).to_a,
      limits: GemJob::LIMITS.slice("playbooks/gems/detect", "playbooks/gems/attempt", "playbooks/gems/repair").transform_keys { it.split("/").last },
      kinds: finished.group(:kind).count, spent: finished.group(:kind).sum(:cost_usd),
      outcomes: finished.group(:outcome).count,
      runs: Run.includes(:work_items).order(started_at: :desc, id: :desc).limit(RECENT).to_a
    )
  end
end

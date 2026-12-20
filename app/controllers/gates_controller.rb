# The gate's page: what it asks of a worker's result, its verdicts so far, whether GitHub's CI
# agreed with what it let through, and the pull requests it has open.
class GatesController < ApplicationController
  PUSHED = %w[proposed refreshed].freeze
  PASSED = (PUSHED + %w[ready]).freeze
  REFUSED = %w[refused repair_failed].freeze
  RECENT = 25

  open_to_visitors :show

  def show
    judged = Run.finished.where(outcome: PASSED + REFUSED)
    render Views::Gates::Show.new(
      verdicts: judged.group(:outcome).count, tiers: judged.where(outcome: PASSED).group(:tier).count,
      ci: Run.finished.where.not(pushed_commit: nil).group(:ci_state).count,
      # Pushed by a run that didn't note which commit it pushed, so its CI can't be read back.
      untraced: judged.where(outcome: PUSHED, pushed_commit: nil).count,
      pulls: Overview.new.pulls,
      runs: judged.includes(:work_items).order(finished_at: :desc, id: :desc).limit(RECENT).to_a
    )
  end
end

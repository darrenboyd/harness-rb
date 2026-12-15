# How much model spend is allowed, and how much of it is already committed.
#
# There are two limits per calendar month: one per project, and one across everything. A run that
# can spend is checked against both before it starts, for the full amount it is allowed to spend,
# not the amount it will probably spend. What counts as committed:
#
#   a finished run   what it cost, or its full allowance if it left no figure (an agent killed
#                    by its time limit never reports one)
#   a running run    its full allowance, reserved, so two runs can't both spend the last dollar
#
# The limits are set by a person and never by the harness: a limit that followed spending would
# rise with it, and limit nothing. What the harness does is keep the evidence a person needs to
# set them: what the runs that could spend have cost.
module Budget
  Over = Class.new(StandardError)

  MIN_RUNS = 5         # fewer runs than this say too little to set a limit from
  MARGIN = 2           # a per-run limit worth suggesting is this many times the dearest run seen
  STEP = "0.25".to_d   # and is rounded up to a multiple of this

  # What the runs that could spend have cost. `at_limit` is how many cost all they were allowed:
  # they were cut off, or left no figure, so what they would have cost isn't known.
  Evidence = Data.define(:runs, :typical, :dearest, :at_limit)

  module_function

  def total = Rails.application.config_for(:harness).fetch(:monthly_budget_usd).to_d

  # Committed this calendar month: on one project, or across all of them.
  def committed(project = nil, now: Time.current)
    runs = Run.where(started_at: now.beginning_of_month..)
    runs = runs.where(project:) if project
    runs.finished.sum(:cost_usd) + runs.running.sum(:budget_usd)
  end

  # Why a run allowed to spend `amount` on this project can't start, or nil if it can.
  def refusal(project, amount)
    return if amount.zero?

    limits = { "#{project.name}'s monthly budget" => [ project.monthly_budget_usd, committed(project.name) ],
               "the monthly budget for everything" => [ total, committed ] }
    limits.each do |name, (limit, used)|
      next if used + amount <= limit
      return format("%s is $%.2f, $%.2f is committed, and this run may spend up to $%.2f", name, limit, used, amount)
    end
    nil
  end

  # Every finished run that was allowed to spend, on one project or across all of them. A run
  # with no model has no allowance and isn't evidence of anything here.
  def evidence(project = nil)
    runs = Run.finished.where("budget_usd > 0")
    runs = runs.where(project:) if project
    costs = runs.pluck(:cost_usd, :budget_usd)
    sorted = costs.map(&:first).sort
    Evidence.new(runs: costs.size, typical: sorted[(sorted.size - 1) / 2], dearest: sorted.last, at_limit: costs.count { |cost, limit| cost >= limit })
  end

  # The per-run limit the evidence supports, or nil while there is too little of it: the
  # dearest run seen, with room to spare, so an ordinary run never meets the limit and a run
  # that has gone wrong meets it soon.
  def suggested_run_limit(evidence)
    return nil if evidence.runs < MIN_RUNS

    (evidence.dearest * MARGIN / STEP).ceil * STEP
  end

  def check!(project, amount) = refusal(project, amount)&.then { raise Over, it }
end

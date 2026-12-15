# One repository the harness works on, and the settings the harness keeps about it.
#
# These live here, in the control plane, and not in the repository: a budget the repository
# could edit is a budget a worker could raise.
class Project < ApplicationRecord
  validates :name, presence: true, uniqueness: true
  validates :owner, :repo, presence: true
  validates :monthly_budget_usd, :run_budget_usd, numericality: { greater_than_or_equal_to: 0 }
end

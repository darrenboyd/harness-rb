# One repository the harness works on, and the settings the harness keeps about it.
#
# These live here, in the control plane, and not in the repository: a budget the repository
# could edit is a budget a worker could raise.
class Project < ApplicationRecord
  validates :name, presence: true, uniqueness: true
  validates :owner, :repo, presence: true
  validates :monthly_budget_usd, :run_budget_usd, numericality: { greater_than_or_equal_to: 0 }

  # What a visitor is told a project is called: its public name, and never its own. One with no
  # public name is "project 3", and a name that isn't a project's at all is "a project".
  def self.shown_to_visitors(name)
    names = Current.public_names ||= pluck(:name, :public_name, :id).to_h { |own, shown, id| [ own, shown.presence || "project #{id}" ] }
    names.fetch(name, "a project")
  end
end

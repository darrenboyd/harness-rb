# One pull request the harness opened, and what became of it. Kept up to date from GitHub by
# TrackRecord; only whether it caused a problem can also be said by a person.
class Proposal < ApplicationRecord
  FOUND_BY = %w[reverted moved_back person dismissed].freeze

  validates :state, inclusion: { in: %w[open merged closed] }
  validates :problem_found_by, inclusion: { in: FOUND_BY }, allow_nil: true

  # Opened again after it was closed: how it ends is to be read again.
  before_save -> { assign_attributes(settled_at: nil, edited: nil, overtaken: nil) }, if: -> { state == "open" }

  scope :merged, -> { where(state: "merged") }

  def problem? = problem_found_by.present? && problem_found_by != "dismissed"

  def found_problem(how, what, by: nil, at: Time.current) = update!(problem_found_by: how, problem: what, problem_person: by, problem_at: at)

  # A person says it caused no problem. Kept, so what was detected isn't reported again.
  def dismiss_problem(by:, at: Time.current) = update!(problem_found_by: "dismissed", problem: nil, problem_person: by, problem_at: at)
end

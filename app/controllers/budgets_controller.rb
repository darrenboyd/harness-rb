# The limits on what the harness may spend, beside what its runs have cost. Read only: a limit is
# changed by whoever runs the harness, with bin/rails harness:budget, not from a page: a
# signed-in reader may look, and changing a limit takes a shell on the deployment.
class BudgetsController < ApplicationController
  def index
    render Views::Budgets::Index.new(projects: Project.order(:name).to_a)
  end
end

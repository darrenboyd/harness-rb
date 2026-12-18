require "rails_helper"

RSpec.describe "The Budgets page" do
  let!(:project) { Project.create!(name: "shop", owner: "o", repo: "shop", monthly_budget_usd: 10, run_budget_usd: 2) }

  def finished(cost)
    Run.create!(kind: "repair", project: "shop", state: "finished", outcome: "proposed", cost_usd: cost, budget_usd: 2, started_at: Time.current, finished_at: Time.current)
  end

  it "says there are too few runs to suggest anything, and how the limits are changed" do
    get budgets_path

    expect(response.body).to include(">This month</th>", "shop", "$0.00 of $10.00", "the limit pays for 5 runs that spend all they may", "Too few runs to say: 0 of the 5 it takes.",
                                     "Everything", "$0.00 of $25.00", "bin/rails harness:budget PROJECT=name RUN=0.50 MONTH=5")
  end

  it "shows what runs have cost beside the limits, and what that suggests" do
    [ 0.04, 0.02, 0.06, 0.03, 0.13 ].each { finished(it) }
    finished(2)
    get budgets_path

    expect(response.body).to include("$2.28 of $10.00", "$0.0400", "$2.0000", "1 spent all they were allowed", "$4.00 for one run: 2 times the dearest, rounded up.")
  end

  it "is linked from every page, and the home page says what is committed" do
    get root_path

    expect(response.body).to include(budgets_path, "$0.00 of $25.00 this month")
  end
end

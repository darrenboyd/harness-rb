require "rails_helper"

RSpec.describe Budget do
  let(:project) { Project.create!(name: "shop", owner: "acme", repo: "shop", monthly_budget_usd: 5, run_budget_usd: 2) }
  let(:item) { WorkItem.create!(key: "shop:gem:puma:1.0.1", project: project.name, job_type: "gem_upgrade", title: "puma") }

  def finished(cost, started_at: Time.current)
    Run.create!(kind: "repair", project: "shop", state: "finished", outcome: "proposed", cost_usd: cost, budget_usd: 2, started_at:, finished_at: started_at)
  end

  it "counts what finished runs cost this month, and nothing from last month" do
    finished(1.25)
    finished(3, started_at: 1.month.ago)

    expect(described_class.committed("shop")).to eq(1.25)
  end

  it "counts a running run at everything it is allowed to spend" do
    Run.start("repair", [ item ], lease: 10.minutes, budget_usd: 2)

    expect(described_class.committed("shop")).to eq(2)
  end

  it "refuses a run whose allowance doesn't fit in the project's budget" do
    finished(3.5)

    expect(described_class.refusal(project, 2.to_d)).to include("shop's monthly budget is $5.00, $3.50 is committed")
    expect { Run.start("repair", [ item ], lease: 10.minutes, budget_usd: 2) }.to raise_error(Budget::Over)
    expect(item.reload.state).to eq("queued")
  end

  it "refuses a run that fits its project but not the budget for everything" do
    other = Project.create!(name: "blog", owner: "acme", repo: "blog", monthly_budget_usd: 100)
    Run.create!(kind: "repair", project: "blog", state: "finished", outcome: "proposed", cost_usd: 24, started_at: Time.current, finished_at: Time.current)

    expect(described_class.refusal(project, 2.to_d)).to include("the monthly budget for everything is $25.00, $24.00 is committed")
    expect(described_class.refusal(other, 1.to_d)).to be_nil
  end

  describe "what runs have cost" do
    it "counts only finished runs that could spend, and knows the typical and the dearest" do
      [ 0.04, 0.02, 0.1 ].each { finished(it) }
      Run.create!(kind: "attempt", project: "shop", state: "finished", outcome: "proposed", cost_usd: 0, budget_usd: 0, started_at: Time.current, finished_at: Time.current)
      Run.start("repair", [ item ], lease: 10.minutes, budget_usd: 2)
      Run.create!(kind: "repair", project: "blog", state: "finished", outcome: "proposed", cost_usd: 1, budget_usd: 2, started_at: Time.current, finished_at: Time.current)

      expect(described_class.evidence("shop")).to have_attributes(runs: 3, typical: 0.04, dearest: 0.1, at_limit: 0)
      expect(described_class.evidence).to have_attributes(runs: 4, dearest: 1)
    end

    it "counts a run that spent all it was allowed, or left no figure, as having met its limit" do
      finished(2)
      finished(0.5)

      expect(described_class.evidence("shop")).to have_attributes(runs: 2, at_limit: 1)
    end

    it "has nothing to say with no runs" do
      expect(described_class.evidence("shop")).to have_attributes(runs: 0, typical: nil, dearest: nil, at_limit: 0)
    end

    it "suggests a limit for one run only once there are enough runs: twice the dearest, rounded up" do
      [ 0.04, 0.02, 0.06, 0.03 ].each { finished(it) }
      expect(described_class.suggested_run_limit(described_class.evidence("shop"))).to be_nil

      finished(0.13)
      expect(described_class.suggested_run_limit(described_class.evidence("shop"))).to eq(0.5)
    end

    it "suggests more than the limit when runs have been meeting it" do
      5.times { finished(2) }

      expect(described_class.suggested_run_limit(described_class.evidence("shop"))).to eq(4)
    end
  end

  it "never refuses a run that can't spend" do
    project.update!(monthly_budget_usd: 0)

    expect { Run.start("attempt", [ item ], lease: 10.minutes) }.not_to raise_error
  end
end

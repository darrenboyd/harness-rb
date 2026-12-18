require "rails_helper"

RSpec.describe "The worker's page" do
  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  def item(name)
    WorkItem.create!(key: "shop:gem:#{name}:1.0.1", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 1, title: "#{name} 1.0.0 → 1.0.1")
  end

  it "says what the worker is for and what a run is allowed, when there are no runs" do
    get worker_path

    expect(response.body).to include("Does the work in a sealed container.", "Must never hold a key that can push.", "Idle. No run holds a project.",
                                     "Longest one repair step may take", "40 minutes", "No run has finished yet.", "No run yet.")
  end

  it "counts the kinds of run, says how runs ended and what they cost, and lists the latest" do
    Run.start("attempt", [ item("puma") ], lease: 10.minutes).finish("broke")
    repair = Run.start("repair", [ WorkItem.find_by!(title: "puma 1.0.0 → 1.0.1") ], lease: 10.minutes, was: "needs_human", budget_usd: 2)
    repair.finish("proposed")
    repair.update!(cost_usd: 0.41, model: "claude-test")
    live = Run.start("attempt", [ item("rack") ], lease: 10.minutes)

    get worker_path

    expect(response.body).to include("attempt #{live.record}", "rack 1.0.0 → 1.0.1, started", "A model fixing an attempt that broke a check.", "$0.41",
                                     "It broke a check, and wasn&#39;t repaired", "a pull request was opened", "$0.41, claude-test", "no model", %(href="#{run_path(repair)}"))
    expect(response.body).not_to include("Idle.")
    expect(response.body.index(">proposed<")).to be < response.body.index(">broke<")
  end

  it "is where the home page's worker card leads" do
    get root_path

    expect(response.body).to include(%(href="#{worker_path}"))
  end
end

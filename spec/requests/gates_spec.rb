require "rails_helper"

RSpec.describe "The gate's page" do
  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  def item(name, **attributes)
    WorkItem.create!(key: "shop:gem:#{name}:1.0.1", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 1, title: "#{name} 1.0.0 → 1.0.1", **attributes)
  end

  it "says what the gate is for and what it asks, when nothing has reached it" do
    get gate_path

    expect(response.body).to include("Checks the result and opens the pull request.", "Must never take the worker&#39;s word.", "only ever to a harness/ branch",
                                     "Did only allowed files change", "No result has reached it yet.", "Nothing has been pushed yet.", "It has no pull request open.", "None yet.")
  end

  it "counts its verdicts, says whether CI agreed, and lists what is open and its latest verdicts" do
    passed = Run.start("attempt", [ item("puma") ], lease: 10.minutes)
    passed.finish("proposed")
    passed.update!(tier: 2, pushed_commit: "abc1234", ci_state: "failed")
    WorkItem.find_by!(title: "puma 1.0.0 → 1.0.1").update!(state: "in_review", pull_number: 7, pull_url: "https://github.com/acme/shop/pull/7")
    refused = Run.start("attempt", [ item("rack") ], lease: 10.minutes)
    refused.finish("refused")
    Run.start("attempt", [ item("json") ], lease: 10.minutes).finish("not_moved")
    Run.start("attempt", [ item("uri") ], lease: 10.minutes).finish("proposed") # pushed, by a run that didn't note the commit

    get gate_path

    expect(response.body).to include("Let through: a pull request was opened", "Refused: nothing was pushed", "tier 2 1", "CI failed: it disagreed with the gate",
                                     "shop #7", "nothing pushed", %(href="#{run_path(refused)}"), "rack 1.0.0 → 1.0.1")
    expect(response.body).to include("Not known: the run didn&#39;t note which commit it pushed", "CI not known")
    expect(response.body.scan("nothing pushed").size).to eq(1)
    expect(response.body).not_to include("json 1.0.0")
  end

  it "is where the home page's gate card leads" do
    get root_path

    expect(response.body).to include(%(href="#{gate_path}"))
  end
end

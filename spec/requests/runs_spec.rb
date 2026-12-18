require "rails_helper"

RSpec.describe "A run's trace" do
  let(:item) { WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", title: "puma 1.0.0 → 1.0.1") }
  let(:run) { Run.start("attempt", [ item ], lease: 10.minutes) }

  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }
  after { FileUtils.rm_rf(run.record_path) }

  it "shows what happened, the checks and the change, with the agent's words escaped" do
    run.record_path.join("gates-after").mkpath
    run.record_path.join("gates-after/rspec.result").write("fail\n")
    run.record_path.join("gates-after/rspec.txt").write("1 example, 1 failure\n")
    run.record_path.join("changes.diff").write("-    puma (1.0.0)\n+    puma (1.0.1)\n")
    run.log("said", "All checks pass <script>alert(1)</script>", source: "agent")
    run.finish("broke")

    get run_path(run)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("puma 1.0.0 → 1.0.1 (needs human)", "❌ rspec", "1 example, 1 failure", "+    puma (1.0.1)", "broke; puma 1.0.0 → 1.0.1 is now needs human")
    expect(response.body).to include("&lt;script&gt;alert(1)&lt;/script&gt;")
    expect(response.body).not_to include("<script>alert(1)")
    expect(response.body).to include("Rules", Versions.policy, "Model", "none")
  end

  it "shows what GitHub's CI said, and links only to web pages" do
    run.finish("proposed")
    run.update!(pushed_commit: "abc1234def", ci_state: "failed", ci_checks: [ { "name" => "test", "result" => "failure", "url" => "https://ci.example.com/1" }, { "name" => "odd", "result" => "success", "url" => "javascript:alert(1)" } ])

    get run_path(run)

    expect(response.body).to include("Failed on abc1234", "The worker&#39;s checks passed and GitHub&#39;s didn&#39;t.", 'href="https://ci.example.com/1"', "odd: success")
    expect(response.body).not_to include("javascript:")
    get work_path
    expect(response.body).to include("CI failed")
  end

  it "shows a run whose files aren't here" do
    get run_path(run)

    expect(response.body).to include("still running", "files aren&#39;t on this machine")
  end
end

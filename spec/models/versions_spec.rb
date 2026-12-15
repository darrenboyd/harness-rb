require "rails_helper"

RSpec.describe Versions do
  let(:item) { WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", title: "puma 1.0.0 → 1.0.1") }

  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  describe ".digest" do
    let(:root) { Pathname(Dir.mktmpdir) }

    before { root.join("a.rb").write("one"); root.join("b.rb").write("two") }

    it "is the same for the same files and changes when any of them changes" do
      before = described_class.digest(%w[a.rb b.rb], root:)

      expect(described_class.digest(%w[a.rb b.rb], root:)).to eq(before)
      root.join("b.rb").write("two, edited")
      expect(described_class.digest(%w[a.rb b.rb], root:)).not_to eq(before)
    end

    it "fails when a file it should cover is gone, so a renamed rule file can't drop out unnoticed" do
      expect { described_class.digest(%w[a.rb gone.rb], root:) }.to raise_error(Errno::ENOENT)
    end
  end

  it "covers files that exist" do
    expect(described_class.policy).to match(/\A\h{12}\z/)
    expect(described_class.prompt).to match(/\A\h{12}\z/)
  end

  it "is noted on every run when it starts: the rules always, the instructions only for an agent" do
    attempt = Run.start("attempt", [ item ], lease: 10.minutes)
    attempt.finish("broke")
    repair = Run.start("repair", [ item ], lease: 10.minutes, was: "queued", budget_usd: 1)

    expect(attempt).to have_attributes(policy_version: described_class.policy, prompt_version: nil, model: nil, harness_commit: be_present)
    expect(repair).to have_attributes(policy_version: described_class.policy, prompt_version: described_class.prompt)
  end

  it "takes the model from what the agent reported, not from what was asked for" do
    run = Run.start("repair", [ item ], lease: 10.minutes, budget_usd: 1)
    run.record_path.mkpath
    run.record_path.join("events.jsonl").write({ type: "system", subtype: "init", model: "claude-sonnet-5-5", claude_code_version: "2.1.340", tools: [] }.to_json + "\n")

    run.finish("proposed")

    expect(run).to have_attributes(model: "claude-sonnet-5-5", agent_version: "2.1.340")
  ensure
    FileUtils.rm_rf(run.record_path)
  end
end

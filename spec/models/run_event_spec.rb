require "rails_helper"

RSpec.describe RunEvent do
  let(:item) { WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", title: "puma 1.0.0 → 1.0.1") }
  let(:run) { Run.start("attempt", [ item ], lease: 10.minutes) }

  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  it "numbers a run's events in the order they were written" do
    run.log("step", "playbooks/gems/attempt")
    run.finish("not_moved")

    expect(run.events.pluck(:seq, :source, :kind)).to eq([ [ 1, "harness", "started" ], [ 2, "harness", "step" ], [ 3, "harness", "finished" ] ])
    expect(run.events.last.summary).to eq("not moved; puma 1.0.0 → 1.0.1 is now queued")
  end

  it "can't be changed or deleted once written" do
    event = run.events.first

    expect { event.update!(summary: "something tidier") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { event.destroy }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect { run.destroy }.to raise_error(ActiveRecord::DeleteRestrictionError)
  end

  describe ".from_agent_line" do
    def events(hash) = described_class.from_agent_line(hash.to_json).map { [ it[:kind], it[:summary] ] }

    it "splits an assistant message into what it said and each tool it used" do
      message = { type: "assistant", message: { content: [ { type: "text", text: "I'll look." }, { type: "tool_use", name: "Read", input: { file_path: "Gemfile" } } ] } }

      expect(events(message)).to eq([ [ "said", "I'll look." ], [ "tool_use", 'Read {"file_path":"Gemfile"}' ] ])
    end

    it "tells a tool's error from its result" do
      message = { type: "user", message: { content: [ { type: "tool_result", content: "ok" }, { type: "tool_result", content: "no such file", is_error: true } ] } }

      expect(events(message)).to eq([ [ "tool_result", "ok" ], [ "tool_error", "no such file" ] ])
    end

    it "lists each denied tool call before the result" do
      result = { type: "result", subtype: "success", num_turns: 5, total_cost_usd: 0.0468, duration_ms: 41_000,
                 permission_denials: [ { tool_name: "Bash", tool_input: { command: "curl example.com" } } ] }

      expect(events(result)).to eq([ [ "denied", 'Bash {"command":"curl example.com"}' ], [ "result", "success: 5 turns, $0.0468, 41 s" ] ])
    end

    it "keeps a line it can't read, and ignores bookkeeping" do
      expect(described_class.from_agent_line("not json").sole[:kind]).to eq("unreadable")
      expect(events({ type: "system", subtype: "thinking_tokens" })).to be_empty
    end
  end

  it "copies an agent's stream into the record when the run finishes, once" do
    run.record_path.mkpath
    run.record_path.join("events.jsonl").write([ { type: "assistant", message: { content: [ { type: "text", text: "Done." } ] } },
                                                 { type: "result", subtype: "success", num_turns: 1, total_cost_usd: 0.01, duration_ms: 1000 } ].map(&:to_json).join("\n"))
    run.finish("proposed")
    run.import_agent_events

    expect(run.events.pluck(:source, :kind)).to eq([ %w[harness started], %w[agent said], %w[agent result], %w[harness finished] ])
  ensure
    FileUtils.rm_r(run.record_path)
  end
end

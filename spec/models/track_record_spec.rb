require "rails_helper"

RSpec.describe TrackRecord do
  let(:pulls) { [] }
  let(:messages) { [] }
  let(:lock) { "GEM\n  specs:\n    uri (1.1.3)\n" }
  let(:app) { instance_double(GithubApp, token_for: double(value: "t"), bot_login: "h[bot]") }
  let(:record) { described_class.new(app:) }

  before do
    Project.create!(name: "shop", owner: "acme", repo: "shop")
    allow(HarnessPulls).to receive(:list) { pulls }
    allow(HarnessTrack).to receive_messages(edited?: false, lockfile: lock)
    allow(HarnessTrack).to receive(:messages) { messages }
  end

  def pull(number, **with)
    { number:, title: "Bump uri", url: "https://example.com/#{number}", state: "merged", tier: 1, size: "patch", by_model: false, closed_by_harness: false, moved_to: { "uri" => "1.1.3" },
      opened_at: "2026-12-10T00:00:00Z", merged_at: 2.days.ago.iso8601, merge_commit: "ccc333#{number}", head: "a", harness_head: "a" }.merge(with)
  end

  it "keeps each pull request, and reads whether it was edited once, after it is merged" do
    pulls << pull(1, state: "open", merged_at: nil)
    record.call
    expect(HarnessTrack).not_to have_received(:edited?)

    pulls.replace([ pull(1) ])
    2.times { record.call }
    expect(HarnessTrack).to have_received(:edited?).once
    expect(Proposal.sole).to have_attributes(state: "merged", edited: false, tier: 1, size: "patch")
  end

  it "asks whether main had overtaken one that was closed, and starts again if it is reopened" do
    allow(HarnessTrack).to receive(:overtaken?).and_return(true)
    pulls << pull(1, state: "closed", merged_at: nil)
    record.call
    expect(Proposal.sole).to have_attributes(overtaken: true, edited: nil)

    pulls.replace([ pull(1, state: "open", merged_at: nil) ])
    record.call
    expect(Proposal.sole).to have_attributes(overtaken: nil, settled_at: nil)
  end

  it "finds a revert, says so once, and doesn't bring back what a person dismissed" do
    pulls << pull(1) << pull(2)
    messages << "Revert \"Bump uri\"\n\nThis reverts commit ccc3332."

    expect(record.call).to eq([ 'shop: #2 Bump uri: Reverted: Revert "Bump uri"' ])
    expect(record.call).to be_empty
    Proposal.find_by!(number: 2).dismiss_problem(by: "dana@example.com")
    expect(record.call).to be_empty
    expect(Proposal.all.select(&:problem?)).to be_empty
  end

  it "finds a gem main has moved back" do
    pulls << pull(1, moved_to: { "uri" => "1.2.0" })

    expect(record.call).to eq([ "shop: #1 Bump uri: Main now has uri 1.1.3, after 1.2.0" ])
  end

  it "goes on to the next project when one can't be read" do
    Project.create!(name: "blog", owner: "acme", repo: "blog")
    allow(app).to receive(:token_for).with(hash_including(repo: "blog")).and_raise("down")
    pulls << pull(1)

    expect(record.call).to eq([ "blog: couldn't read its pull requests: down" ])
    expect(Proposal.sole.project).to eq("shop")
  end

  it "counts what a person decided on, and leaves out what nobody can say" do
    proposal = ->(state, **with) { Proposal.new(state:, size: "patch", tier: 1, by_model: false, project: "shop", **with) }
    all = [ proposal.("merged", edited: false), proposal.("merged", edited: true, problem_found_by: "person"), proposal.("merged", size: nil), proposal.("closed"),
            proposal.("closed", overtaken: true), proposal.("open"), proposal.("merged", edited: false, size: "major", problem_found_by: "dismissed") ]
    tables = described_class.tables(all)

    expect(tables["Everything"].sole).to have_attributes(merged: 4, unchanged: 2, edited: 1, unknown: 1, closed: 1, problems: 1, decided: 5, decided_known: 4)
    expect(tables["By size of update"].map { [ it.name, it.merged ] }).to eq([ [ "patch", 2 ], [ "major", 1 ], [ "not known", 1 ] ])
  end
end

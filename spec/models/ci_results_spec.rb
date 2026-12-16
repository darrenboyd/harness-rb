require "rails_helper"

RSpec.describe CiResults do
  let(:answers) { {} } # commit => what reading it gives
  let(:lines) { described_class.new(app: :app).call }

  before do
    Project.create!(name: "shop", owner: "acme", repo: "shop")
    allow(HarnessCI).to receive(:reader).with(:app, owner: "acme", repo: "shop").and_return(->(sha) { answers.fetch(sha) })
  end

  def run(sha, finished: 2.hours.ago, project: "shop", **)
    @n = @n.to_i + 1
    Run.create!(kind: "attempt", state: "finished", outcome: "proposed", project:, record: format("a20261216-%06d", @n), pushed_commit: sha, started_at: finished, finished_at: finished, **)
  end

  it "keeps what CI said, and says when it disagrees with the worker" do
    good, bad = run("aaa"), run("bbb")
    answers.merge!("aaa" => [ "passed", [] ], "bbb" => [ "failed", [ { "name" => "test", "result" => "failure", "url" => "u" }, { "name" => "lint", "result" => "success" } ] ])

    expect(lines).to eq([ "shop: CI passed for #{good.record}", "shop: CI failed for #{bad.record} (test), though the worker's checks passed" ])
    expect(bad.reload).to have_attributes(ci_state: "failed", ci_disagrees?: true, ci_failures: [ "test" ])
  end

  it "asks again only while there is an answer to wait for" do
    run("aaa", ci_state: "passed")
    run("bbb", ci_state: "failed")
    run("ccc", finished: 8.days.ago)
    run(nil)
    waiting = run("ddd", ci_state: "running")
    answers["ddd"] = [ "passed", [] ]

    expect(lines).to eq([ "shop: CI passed for #{waiting.record}" ])
  end

  it "doesn't take CI that hasn't appeared yet for no CI" do
    just_now, earlier = run("aaa", finished: 1.minute.ago), run("bbb")
    answers.merge!("aaa" => [ "none", [] ], "bbb" => [ "none", [] ])
    lines

    expect([ just_now, earlier ].map { it.reload.ci_state }).to eq(%w[running none])
  end

  it "says when the App may not look, asks again later, and goes on to the next project" do
    Project.create!(name: "blog", owner: "acme", repo: "blog")
    allow(HarnessCI).to receive(:reader).with(:app, owner: "acme", repo: "blog").and_raise(HarnessCI::NotAllowed, "may not read")
    refused = run("aaa", project: "blog")
    run("bbb")
    answers["bbb"] = [ "passed", [] ]

    expect(lines).to include("blog: may not read", a_string_including("shop: CI passed"))
    expect(refused.reload.ci_state).to eq("not_allowed")
    expect(Run.awaiting_ci(1.day.ago)).to eq([ refused ])
  end

  it "fills in what older runs pushed, from their pull requests" do
    old, merged_into, known = run(nil), run(nil), run("ccc")
    allow(HarnessPulls).to receive(:fetch).and_return([ { run: old.record, harness_head: "aaa" }, { run: merged_into.record, harness_head: "bbb", brought_up_to_date: true },
                                                        { run: known.record, harness_head: "zzz" }, { run: nil, harness_head: "yyy" } ])

    expect(described_class.new(app: :app).fill_in).to eq(1)
    expect([ old, merged_into, known ].map { it.reload.pushed_commit }).to eq([ "aaa", nil, "ccc" ])
  end
end

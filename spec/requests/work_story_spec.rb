require "rails_helper"

RSpec.describe "The page for one piece of work" do
  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  let(:item) do
    WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 1, title: "puma 1.0.0 → 1.0.1",
                     reason: "patch, runtime", facts: { "name" => "puma", "tier_reasons" => [ "patch, runtime" ] }, created_at: 5.days.ago)
  end

  def job(at, action, reason, names: %w[puma])
    record = JobRecord.start(started_by: "schedule", now: at)
    record.turn("shop").decided([ Decide::Decision.new(names.map { { "name" => it } }, action, reason) ])
    record.update!(projects: record.projects.each { it["started_at"] = at.utc.iso8601 })
    record
  end

  it "tells its story in order, by part, from found to merged" do
    item
    3.times { job((4 - it).days.ago, :wait, "only 3 harness pull requests may be open at once") }
    job(26.hours.ago, :attempt, "patch, runtime")
    job(26.hours.ago + 1.minute, :attempt, "something else", names: %w[rack])
    run = Run.start("attempt", [ item ], lease: 10.minutes)
    run.update!(started_at: 25.hours.ago)
    item.update!(pull_number: 7, pull_url: "https://github.com/acme/shop/pull/7")
    run.finish("proposed")
    run.update!(finished_at: 24.hours.ago, tier: 1, pushed_commit: "abc1234", ci_state: "passed", ci_read_at: 23.hours.ago)
    Proposal.create!(project: "shop", number: 7, url: "https://github.com/acme/shop/pull/7", title: "Update puma", state: "merged", edited: false, merged_at: 2.hours.ago)
    item.update!(state: "merged")
    job(1.hour.ago, :skip, "about a later version")

    get work_item_path(item)

    body = response.body
    expect(response).to have_http_status(:ok)
    order = [ "found it", "kept it back for a later turn", "chose it for a worker", "began an attempt", "let it through and opened #7", "read GitHub&#39;s CI: passed", "merged #7" ]
    expect(order.map { body.index(it) }).to eq(order.map { body.index(it) }.compact.sort)
    expect(body).to include("and at the next 2 turns", "as the harness left it", %(href="#{run_path(run)}"), ">Dispatcher<", ">Gate<", ">A person<")
    expect(body).not_to include("something else", "about a later version")
    expect(body.scan("kept it back for a later turn").size).to eq(1)
  end

  it "includes the decision of the job that found it, and tells each decision to do the work" do
    finding = job(2.hours.ago, :report, "tier 3: on this project's sensitive list")
    finding.update!(finished_at: 1.hour.ago)
    item.update!(created_at: 90.minutes.ago)
    2.times { job((30 - it).minutes.ago, :attempt, "patch, runtime") }
    unreached = JobRecord.start(started_by: "schedule", now: 10.minutes.ago)
    unreached.turn("shop").decided([ Decide::Decision.new([ { "name" => "puma" } ], :attempt, "patch, runtime") ], worked: [])

    get work_item_path(item)

    expect(response.body).to include("reported it to a person")
    expect(response.body.index("found it")).to be < response.body.index("reported it to a person")
    expect(response.body.scan("chose it for a worker").size).to eq(3)
    expect(response.body.scan("chose it for a worker, but the job stopped before reaching it").size).to eq(1)
  end

  it "says when the gate refused it and a person asked for another try, and is linked from the work table" do
    run = Run.start("attempt", [ item ], lease: 10.minutes)
    run.finish("refused", detail: "refusing to propose: the guards failed\nmore")
    item.reload.retry!(by: "dana@example.com")

    get work_item_path(item)
    expect(response.body).to include("refused it: nothing was pushed", "refusing to propose: the guards failed", "dana@example.com asked for another try")

    get work_path
    expect(response.body).to include(%(href="#{work_item_path(item)}"))
  end
end

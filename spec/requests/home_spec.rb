require "rails_helper"

RSpec.describe "The home page" do
  let(:project) { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  def item(name, state, **attributes)
    WorkItem.create!(key: "shop:gem:#{name}:1.0.1", project: "shop", job_type: "gem_upgrade", state:, tier: 1,
                     title: "#{name} 1.0.0 → 1.0.1", last_seen_at: 1.hour.ago, **attributes)
  end

  it "names the five parts in order, each with what it must never do" do
    get root_path

    expect(response).to have_http_status(:ok)
    names = %w[Detector Dispatcher Worker Gate Record]
    expect(names.map { response.body.index(">#{it}<") }).to eq(names.map { response.body.index(">#{it}<") }.compact.sort)
    expect(response.body).to include("Must never decide what happens to it", "Must never hold a key that can push", "Must never take the worker&#39;s word")
    expect(response.body).to include("Nothing. No pull request is waiting to be read", "0 pieces of work open", "idle", "nothing yet")
  end

  it "puts first what needs a person: pull requests to read, once each, and work a run parked" do
    project
    item("phlex", "in_review", pull_number: 7, pull_url: "https://github.com/acme/shop/pull/7")
    item("phlex-rails", "in_review", pull_number: 7, pull_url: "https://github.com/acme/shop/pull/7", tier: 2)
    Run.start("attempt", [ item("puma", "queued") ], lease: 10.minutes).finish("refused")
    item("rails", "needs_human", tier: 3)

    get root_path

    expect(response.body.scan("shop #7").size).to eq(1)
    expect(response.body).to include("phlex 1.0.0 → 1.0.1, phlex-rails 1.0.0 → 1.0.1", "tier 2", "shop: puma 1.0.0 → 1.0.1", "Try again", "1 more")
    expect(response.body).to include("4 pieces of work open", "in 1 project", "1 pull request open", "0 passed, 1 refused in 7 days", "0 of 1 run used a model")
    expect(response.body.index("Needs you")).to be < response.body.index("How work moves")
  end

  it "says what the last job held back, and leads from the dispatcher to that job" do
    record = JobRecord.start(started_by: "schedule")
    turn = record.turn("shop")
    turn.decided([ Decide::Decision.new([ { "name" => "pg" } ], :wait, "only 3 may be open") ])
    record.finish

    get root_path

    expect(response.body).to include("1 held back last turn", %(href="#{job_path(record)}"))
  end
end

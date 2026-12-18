require "rails_helper"

RSpec.describe "The detector's page" do
  before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

  def item(name, seen, **facts)
    WorkItem.create!(key: "shop:gem:#{name}:1.1.0", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 2,
                     title: "#{name} 1.0.0 → 1.1.0", last_seen_at: seen,
                     facts: { "name" => name, "distance" => "minor", "groups" => [ "default" ], "direct" => false, "target_age_days" => 9, "tier_reasons" => [ "minor, runtime" ], **facts })
  end

  it "says what the detector is for, and shows the facts it gathered the last time it looked" do
    looked = 1.hour.ago
    item("net-ssh", looked, "family" => "net-scp+net-ssh", "advisories" => [ { "id" => "GHSA-1234", "title" => "A hole" } ])
    item("gone", 2.days.ago)

    get detector_path

    expect(response.body).to include("Finds work.", "Must never decide what happens to it.", "1 found", "net-ssh 1.0.0 → 1.1.0", "moves with net-scp",
                                     "GHSA-1234: A hole", "runtime", "needed by another gem", "9 days ago", "tier 2", "minor, runtime")
    expect(response.body).not_to include("gone 1.0.0")
  end

  it "says when the last turn at a project failed, and when nothing was found" do
    record = JobRecord.start(started_by: "schedule")
    record.turn("shop").failed("RuntimeError: detection failed: could not reach the index\nmore")

    get detector_path

    expect(response.body).to include("The last job&#39;s turn here failed: RuntimeError: detection failed: could not reach the index", "Nothing found.")
    expect(response.body).not_to include("more")
  end

  it "is where the home page's detector card leads" do
    get root_path

    expect(response.body).to include(%(href="#{detector_path}"))
  end
end

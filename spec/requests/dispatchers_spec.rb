require "rails_helper"

RSpec.describe "The dispatcher's page" do
  before { %w[blog shop].each { Project.create!(name: it, owner: "acme", repo: it) } }

  it "says what the dispatcher is for, what starts it and the limits it decides under" do
    get dispatcher_path

    expect(response.body).to include("Decides what happens next.", "Must never do the work itself.", "No job is queued or running now.",
                                     "Pull requests it keeps open for one project", "Decided for blog", "no turn yet")
  end

  it "shows what was decided in each project's latest turn, grouped, with what each decision means" do
    old = JobRecord.start(started_by: "schedule", now: 2.days.ago)
    old.turn("shop").decided([ Decide::Decision.new([ { "name" => "rack" } ], :attempt, "an older turn") ])
    record = JobRecord.start(started_by: "github")
    turn = record.turn("shop")
    decisions = [ Decide::Decision.new([ { "name" => "pg" } ], :wait, "only 3 harness pull requests may be open at once"),
                  Decide::Decision.new([ { "name" => "phlex" }, { "name" => "phlex-rails" } ], :attempt, "a family, attempted together") ]
    turn.decided(decisions, worked: [])
    record.finish

    get dispatcher_path

    expect(response.body).to include("attempt (1): Give it to a worker now", "phlex + phlex-rails", "Not reached", "wait (1): Held back by a limit",
                                     "only 3 harness pull requests may be open at once", "started by a change on GitHub", %(href="#{job_path(record)}"))
    expect(response.body).not_to include("an older turn")
    expect(response.body.index("attempt (1)")).to be < response.body.index("wait (1)")
  end

  it "says when a turn failed, and when a job is running or the harness is stopped" do
    JobRecord.start(started_by: "schedule").turn("blog").failed("RuntimeError: detection failed")
    allow(GemUpgradesJob).to receive(:current).and_return([ :running, 2.minutes.ago ])
    KillSwitch.engage("testing")

    get dispatcher_path

    expect(response.body).to include("The turn failed: RuntimeError: detection failed", "A job is running now", "Stopped: testing")
  ensure
    KillSwitch.release
  end
end

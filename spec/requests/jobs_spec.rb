require "rails_helper"

RSpec.describe "Starting the gem job from the home page" do
  include ActiveJob::TestHelper

  after { KillSwitch.release }

  it "queues the scheduled job, passing on nothing from the request" do
    expect { post jobs_path, params: { push: "true", project: "shop", max: "50" } }.to have_enqueued_job(GemUpgradesJob).with(by: "dana@example.com")

    expect(response).to redirect_to(root_path)
    expect(flash[:notice]).to include("queued")
  end

  it "queues nothing while one is queued or running" do
    allow(GemUpgradesJob).to receive(:current).and_return([ :running, 2.minutes.ago ])

    expect { post jobs_path }.not_to have_enqueued_job

    expect(flash[:alert]).to include("already")
  end

  it "queues nothing while the harness is stopped" do
    KillSwitch.engage("testing")

    expect { post jobs_path }.not_to have_enqueued_job

    expect(flash[:alert]).to include("Stopped: testing")
  end

  it "offers the button, and shows the job in its place while there is one" do
    get root_path
    expect(response.body).to include("Run the gem job")

    allow(GemUpgradesJob).to receive(:current).and_return([ :running, 2.minutes.ago ])
    get root_path
    expect(response.body).to include("gem job running")
    expect(response.body).not_to include("Run the gem job")
  end

  it "offers no button while the harness is stopped" do
    KillSwitch.engage("testing")

    get root_path

    expect(response.body).not_to include("Run the gem job")
  end

  describe "the record of a job" do
    let(:record) do
      JobRecord.start(started_by: "page").tap do |record|
        failed = record.turn("blog")
        failed.failed("RuntimeError: detection failed: could not reach the index")
        failed.finish
        turn = record.turn("shop")
        turn.puts "shop at abc1234: 3 gems behind, 1 can move, cooldown 7 days"
        turn.decided([ Decide::Decision.new([ { "name" => "puma" } ], :attempt, "patch, runtime"), Decide::Decision.new([ { "name" => "pg" } ], :wait, "only 3 may be open") ])
        turn.finish
        record.finish
      end
    end

    it "is listed on the home page with a line for each project" do
      record

      get root_path

      expect(response.body).to include("Recent jobs", "started by the home page", "failed: RuntimeError: detection failed", "1 attempt, 1 wait", job_path(record))
    end

    it "has a page with every decision, the error, and the runs made during it" do
      Project.create!(name: "shop", owner: "acme", repo: "shop")
      item = WorkItem.create!(key: "shop:gem:puma:8.1.3", project: "shop", job_type: "gem_upgrade", title: "puma 8.1.2 → 8.1.3")
      record.update!(started_at: 1.minute.ago, finished_at: 1.minute.from_now)
      run = Run.start("attempt", [ item ], lease: 10.minutes)

      get job_path(record)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Failed: RuntimeError: detection failed", "only 3 may be open", "patch, runtime", run.record, "3 gems behind")
    end
  end
end

require "rails_helper"

RSpec.describe "The work page" do
  it "lists work items under their states" do
    WorkItem.create!(key: "shop:gem:puma:8.1.3", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 1,
                     title: "puma 8.1.2 → 8.1.3", reason: "patch, runtime", last_seen_at: 1.hour.ago)
    WorkItem.create!(key: "shop:gem:net-scp:4.2.2", project: "shop", job_type: "gem_upgrade", state: "in_review", tier: 0,
                     title: "net-scp 4.2.1 → 4.2.2", last_seen_at: 1.hour.ago)

    get work_path

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("puma 8.1.2 → 8.1.3", "patch, runtime", "in review", "net-scp 4.2.1 → 4.2.2")
    expect(response.body.index("in review")).to be < response.body.index("queued")
  end

  it "says so when nothing has been detected" do
    get work_path

    expect(response.body).to include("Nothing detected yet")
  end

  describe "trying parked work again" do
    let(:item) do
      WorkItem.create!(key: "shop:gem:puma:8.1.3", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 1,
                       title: "puma 8.1.2 → 8.1.3", reason: "patch, runtime", last_seen_at: 1.hour.ago)
    end

    before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

    it "offers the button only on work a run parked, and un-parks it without starting anything" do
      get work_path
      expect(response.body).not_to include("Try again")

      Run.start("attempt", [ item ], lease: 10.minutes).finish("refused")
      get work_path
      expect(response.body).to include("Try again")

      expect { post retry_work_item_path(item) }.not_to have_enqueued_job
      expect(response).to redirect_to(root_path)
      expect(flash[:notice]).to include("puma 8.1.2 → 8.1.3 will be tried again")
      expect(item.reload.state).to eq("queued")
    end

    it "refuses work that isn't parked" do
      post retry_work_item_path(item)

      expect(flash[:alert]).to include("nothing to try again")
      expect(item.reload).to have_attributes(state: "queued", retries: [])
    end
  end
end

require "rails_helper"

# The samples are a second database read by the same pages under /samples. These tests are what
# keeps the two apart: the samples show everything to anyone, nothing there can be changed, and
# the real harness neither holds nor shows any of it.
RSpec.describe "The sample harness", signed_out: true do
  def among_samples(&) = ApplicationRecord.connected_to(shard: :samples) { Current.set(sample: true, &) }

  before { among_samples { load Rails.root.join("samples/shop.rb") } }

  let(:pagy) { among_samples { WorkItem.find_by!(key: "shop:gem:pagy:43.8.9") } }
  let(:repair) { among_samples { Run.find_by!(record: "r-pagy") } }
  let(:attempt) { among_samples { Run.find_by!(record: "a-pagy") } }
  let(:job) { among_samples { JobRecord.sole } }
  let(:pages) do
    [ "/samples", "/samples/detector", "/samples/dispatcher", "/samples/worker", "/samples/gate", "/samples/record", "/samples/work",
      "/samples/work/#{pagy.id}", "/samples/runs/#{attempt.id}", "/samples/runs/#{repair.id}", "/samples/jobs/#{job.id}" ]
  end

  it "can be read by anyone, every page of it, and says on each that these are samples" do
    pages.each do |path|
      get path
      expect(response).to have_http_status(:ok), path
      expect(response.body).to include("These are samples"), path
      expect(response.body).not_to include("You are reading a working harness"), path
    end
  end

  it "tells the story of the upgrade that broke the app and the model's repair" do
    get "/samples/work/#{pagy.id}"
    expect(response.body).to include("pagy 9.4.0 → 43.8.9", "shop", "chose it for a worker", "ended: broke", "a model began a repair (r-pagy)",
                                     "let it through and opened #12", "merged #12", "as the harness left it", %(href="/samples/runs/#{repair.id}"))
  end

  it "shows a run in full: the failing check, the diff, and what the model did and was refused" do
    get "/samples/runs/#{attempt.id}"
    expect(response.body).to include("❌ rspec", "uninitialized constant Pagy::Backend", "$0, no model")

    get "/samples/runs/#{repair.id}"
    expect(response.body).to include("claude-sonnet-5-5", "$0.0914 of $2.00 allowed", "include Pagy::Method", "pagy.series_nav",
                                     "There is no network here", "a repair may not change a spec", "Passed on d3a7f0c")
  end

  it "shows the job, with what was decided for every gem" do
    get "/samples/jobs/#{job.id}"
    expect(response.body).to include("tier 3: on this project", "opened #12 (draft)", "r-pagy proposed")
  end

  it "keeps a reader among the samples, but for the one way back" do
    pages.each do |path|
      get path
      links = response.body.scan(/href="([^"]*)"/).flatten.reject { it.start_with?("/assets") }
      expect(links - [ "/" ]).to all(start_with("/samples")), path
      expect(links).to include("/")
    end
  end

  it "has no route that isn't a read" do
    among = Rails.application.routes.routes.select { it.defaults[:world] }

    expect(among.size).to eq(10)
    expect(among.map(&:verb)).to all(eq("GET"))
    expect(among.map { it.path.spec.to_s }).to all(start_with("/samples"))
  end

  it "offers nothing to press, and answers nothing that isn't a read" do
    pages.each do |path|
      get path
      expect(response.body).not_to include("<form", "<button"), path
    end

    expect do
      post "/samples/jobs"
      post "/samples/work_items/#{pagy.id}/retry"
      [ :post, :patch, :delete ].each { |verb| public_send(verb, "/samples/work/#{pagy.id}") }
    end.not_to have_enqueued_job
    expect(response).to have_http_status(:not_found)
  end

  it "is not reached by a parameter: only the path says a request is among the samples" do
    get budgets_path(world: "samples")
    expect(response).to redirect_to(new_session_path)
    get "/samples/budgets"
    expect(response).to have_http_status(:not_found)

    expect { post jobs_path(world: "samples") }.not_to have_enqueued_job
    expect(response).to redirect_to(new_session_path)
  end

  it "is nowhere in the real harness: not in its tables, and not on its pages" do
    expect([ Project, WorkItem, Run, RunEvent, JobRecord, Proposal ].map(&:count)).to all(eq(0))

    [ root_path, work_path, worker_path, gate_path, track_record_path ].each do |path|
      get path
      expect(response.body).not_to include("pagy", "io-console", "shop"), path
    end
    get "/runs/#{repair.id}"
    expect(response).to redirect_to(new_session_path)
  end

  it "is filled by one command, which empties it first and so can be run again, with every address unchanged" do
    require "rake"
    Rails.application.load_tasks if Rake::Task.tasks.empty?

    2.times { expect { Rake::Task["harness:samples"].execute }.to output(/1 project, 3 pieces of work, 3 runs, 47 events/).to_stdout }

    # Each sample keeps its address however often that is done.
    expect(among_samples { [ WorkItem.order(:id).pluck(:id, :title).last, Run.order(:id).pluck(:id, :record).last, JobRecord.pluck(:id) ] })
      .to eq([ [ 3, "stripe 15.2.0 → 16.0.0" ], [ 3, "r-pagy" ], [ 1 ] ])
  end
end

RSpec.describe "A person who has signed in" do
  it "is shown the same samples as anyone, with nothing to press, and a way in from the real pages" do
    ApplicationRecord.connected_to(shard: :samples) { Current.set(sample: true) { load Rails.root.join("samples/shop.rb") } }

    get root_path
    expect(response.body).to include('href="/samples"')

    get "/samples"
    expect(response.body).to include("These are samples", "Waiting for a person")
    expect(response.body).not_to include("<form", "<button", "dana@example.com")
  end
end

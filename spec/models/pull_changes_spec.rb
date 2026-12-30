require "rails_helper"

RSpec.describe PullChanges do
  let(:pulls) { { "shop" => [], "blog" => [] } }
  let(:app) { instance_double(GithubApp, token_for: double(value: "t"), bot_login: "acme-harness[bot]") }

  before do
    %w[shop blog].each do |name|
      Project.create!(name:, owner: "acme", repo: name)
      JobRecord.start(started_by: "schedule").turn(name)
    end
    JobRecord.find_each { |job| job.update!(projects: job.projects.map { it.merge("started_at" => 1.hour.ago.utc.iso8601) }) }
    allow(app).to receive(:request) do |_, path, **|
      pulls.fetch(path[%r{/repos/acme/(\w+)/pulls}, 1]).then { it.is_a?(Exception) ? raise(it) : it }
    end
  end

  def pull(number, state, at: 10.minutes.ago, by_harness: false, branch: "harness/gem-puma-1.0.#{number}", by: "acme-harness[bot]", from: "acme/shop")
    time = at.utc.iso8601
    { "number" => number, "html_url" => "https://github.com/acme/shop/pull/#{number}", "state" => state == "open" ? "open" : "closed",
      "merged_at" => (time if state == "merged"), "closed_at" => (time unless state == "open"), "user" => { "login" => by },
      "head" => { "ref" => branch, "repo" => { "full_name" => from } }, "base" => { "repo" => { "full_name" => "acme/shop" } },
      "body" => "<!-- harness-key: shop:gem:puma:1.0.#{number} -->\n#{"<!-- harness-closed: on-main -->" if by_harness}" }
  end

  def news(**) = described_class.new(app:).call(**)

  it "says which project has a pull request merged or closed since its last job began" do
    pulls["shop"] = [ pull(3, "open"), pull(2, "closed"), pull(1, "merged") ]
    pulls["blog"] = [ pull(1, "merged", at: 2.hours.ago) ]

    expect(news).to eq("shop" => "#1 was merged and #2 was closed")
  end

  it "shows on the Work page what happened" do
    pulls["shop"] = [ pull(1, "merged") ]
    news

    expect(WorkItem.sole).to have_attributes(state: "merged", pull_number: 1)
  end

  it "has no news of what the harness closed itself, or of other people's pull requests" do
    pulls["shop"] = [ pull(1, "closed", by_harness: true), pull(2, "merged", branch: "dana/fix") ]

    expect(news).to be_empty
  end

  it "has no news of a pull request from a harness branch that the harness didn't open" do
    pulls["shop"] = [ pull(1, "closed", by: "dana"), pull(2, "closed", from: "stranger/shop") ]

    expect(news).to be_empty
    expect(WorkItem.count).to eq(0)
  end

  it "waits until a person has stopped merging" do
    pulls["shop"] = [ pull(1, "merged"), pull(2, "merged", at: 30.seconds.ago) ]

    expect(news).to be_empty
    expect(news(now: 3.minutes.from_now)).to eq("shop" => "#1 was merged and #2 was merged")
  end

  it "goes by the last job that could do something, and waits for a project's first" do
    JobRecord.start(started_by: "command", dry: true).turn("shop")
    pulls["shop"] = [ pull(1, "merged") ]
    expect(news.keys).to eq([ "shop" ])

    JobRecord.start(started_by: "github").turn("shop")
    expect(news).to be_empty

    JobRecord.delete_all
    expect(news).to be_empty
  end

  it "goes on to the next project when one can't be read" do
    pulls["blog"] = GithubApp::Error.new("502", 502)
    pulls["shop"] = [ pull(1, "merged") ]

    expect(news.keys).to eq([ "shop" ])
  end
end

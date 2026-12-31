require "rails_helper"

RSpec.describe Enrolment do
  # Stands in for the GitHub App: answers by path, and a missing answer is a 404.
  let(:app_class) do
    Class.new do
      def initialize(answers) = @answers = answers
      def jwt = "jwt"
      def token_for(**) = GithubApp::Token.new(value: "t", expires_at: Time.now, permissions: {}, repositories: [])
      def default_branch(**) = "trunk"
      def request(_method, path, **) = @answers.fetch(path) { raise GithubApp::Error.new("GitHub GET #{path}: 404 Not Found", 404) }
    end
  end
  let(:answers) do
    { "/repos/acme/shop/installation" => { "permissions" => { "contents" => "write", "pull_requests" => "write", "checks" => "read", "statuses" => "read", "metadata" => "read" } },
      "/repos/acme/shop/contents/Gemfile.lock" => {},
      "/repos/acme/shop/contents/.harness.yml" => { "content" => Base64.encode64(settings) } }
  end
  let(:settings) { "setup: bundle install\nchecks:\n  rspec: bundle exec rspec\n  audit: bin/bundler-audit check\n" }
  let(:image) { ->(_tag) { [ true, "PATH=/bin\nRUBY_VERSION=3.4.7\n" ] } }

  def enrolment(name = "acme/shop") = described_class.new(name, app: app_class.new(answers), image:)
  def failed(enrolment) = enrolment.checks.reject(&:ok).map { [ it.name, it.detail ] }

  it "enrols a repo the harness can work on, with the limits given" do
    project = enrolment.call(run_budget_usd: 0.5, monthly_budget_usd: 5)

    expect(project.attributes.slice("name", "owner", "repo")).to eq("name" => "shop", "owner" => "acme", "repo" => "shop")
    expect([ project.run_budget_usd, project.monthly_budget_usd ]).to eq([ 0.5, 5 ])
    expect(enrolment.checks.map(&:detail)).to eq([ "installed on acme/shop, and may write contents, write pull_requests, read checks, read statuses",
                                                   "found on trunk", "found on trunk, with checks rspec, audit", "harness-worker:shop is on the worker machine, with Ruby 3.4.7" ])
  end

  it "can be run again, changing only the limits named" do
    enrolment.call(run_budget_usd: 0.5)
    enrolment.call(monthly_budget_usd: 7)

    expect(Project.sole.slice(:run_budget_usd, :monthly_budget_usd).values).to eq([ 0.5, 7 ])
  end

  it "enrols nothing when the App is not installed on the repo, and doesn't ask for a token it can't get" do
    answers.delete("/repos/acme/shop/installation")

    expect(enrolment.call).to be_nil
    expect(Project.count).to eq(0)
    expect(failed(enrolment)).to eq([ [ "GitHub App", "not installed on acme/shop: add the repo to the App's installation (or check the name)" ] ])
  end

  it "says which permission the App is short of" do
    answers["/repos/acme/shop/installation"] = { "permissions" => { "contents" => "read", "metadata" => "read" } }

    expect(enrolment.call).to be_nil
    expect(failed(enrolment).first.last).to include("it needs write on contents and write on pull_requests")
  end

  it "enrols nothing when the repo has no Gemfile.lock" do
    answers.delete("/repos/acme/shop/contents/Gemfile.lock")

    expect(enrolment.call).to be_nil
    expect(failed(enrolment).map(&:first)).to eq([ "Gemfile.lock" ])
  end

  it "enrols nothing when the repo has no .harness.yml" do
    answers.delete("/repos/acme/shop/contents/.harness.yml")

    expect(enrolment.call).to be_nil
    expect(failed(enrolment)).to match([ [ ".harness.yml", a_string_including("has none on trunk") ] ])
  end

  context "when the repo's .harness.yml isn't one the harness would work with" do
    let(:settings) { "setup: bundle install\n" }

    it "enrols nothing, and says what is wrong with it" do
      expect(enrolment.call).to be_nil
      expect(failed(enrolment)).to eq([ [ ".harness.yml", ".harness.yml names no checks" ] ])
    end
  end

  it "says what the worker image was built with" do
    expect(enrolment.checks.last.detail).to eq("harness-worker:shop is on the worker machine, with Ruby 3.4.7")
  end

  context "when the image was built with system packages" do
    let(:image) { ->(_tag) { [ true, "RUBY_VERSION=3.4.7\nHARNESS_PACKAGES=libvips42 libheif1\n" ] } }

    it "names them too" do
      expect(enrolment.checks.last.detail).to eq("harness-worker:shop is on the worker machine, with Ruby 3.4.7, libvips42, and libheif1")
    end
  end

  context "when the worker machine has no image for the repo" do
    let(:image) { ->(_tag) { [ false, "Error response from daemon: No such image: harness-worker:shop\n" ] } }

    it "enrols nothing and says how to build one" do
      expect(enrolment.call).to be_nil
      expect(failed(enrolment)).to eq([ [ "worker image", "harness-worker:shop is not on the worker machine: build it with worker/build-image shop <the project's Ruby version>" ] ])
    end
  end

  context "when the worker machine can't be asked" do
    let(:image) { ->(_tag) { [ false, "HARNESS_DOCKER_HOST is not set, so the worker machine can't be asked" ] } }

    it "counts that as not ready, and says why" do
      expect(enrolment.call).to be_nil
      expect(failed(enrolment).first.last).to eq("couldn't look for harness-worker:shop: HARNESS_DOCKER_HOST is not set, so the worker machine can't be asked")
    end
  end

  it "passes on a GitHub error that isn't a plain no" do
    broken = app_class.new(answers)
    allow(broken).to receive(:request).and_raise(GithubApp::Error.new("GitHub GET /x: 502 Bad Gateway", 502))

    expect { described_class.new("acme/shop", app: broken, image:).call }.to raise_error(GithubApp::Error, /502/)
  end

  it "refuses a name that isn't owner/name, and a repo name another owner's project already has" do
    Project.create!(name: "shop", owner: "other", repo: "shop")

    expect { described_class.new("shop") }.to raise_error(ArgumentError, '"shop" is not owner/name')
    expect { enrolment.call }.to raise_error(ArgumentError, "the name shop is taken by other/shop")
  end
end

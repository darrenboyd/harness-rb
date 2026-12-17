require "rails_helper"

RSpec.describe GemUpgradesJob do
  let(:out) { StringIO.new }
  let(:jobs) { [] }

  before do
    Project.create!(name: "shop", owner: "acme", repo: "shop")
    Project.create!(name: "blog", owner: "acme", repo: "blog")
    allow(GemJob).to receive(:new) do |**options|
      jobs << options
      instance_double(GemJob, worked: []).tap { |job| options[:project].name == "blog" ? allow(job).to(receive(:call).and_raise("no such image")) : allow(job).to(receive(:call)) }
    end
  end

  it "works every project, and one project's failure doesn't stop the next" do
    described_class.new.work(out:)

    expect(jobs.map { it[:project].name }).to eq(%w[blog shop])
    expect(out.string).to include("blog failed: RuntimeError: no such image", "#### shop")
  end

  it "doesn't push unless this environment says the scheduled job may" do
    described_class.new.work(out:)

    expect(jobs.map { it[:push] }).to eq([ false, false ])
  end

  it "takes nothing from the queue that lets it do more" do
    described_class.new.perform("shop", project: { "a" => 1 }, push: true, dry: true, max: 50, repairs: 9, out: nil, by: "dana@example.com")

    expect(jobs.map { it.slice(:push, :dry, :max, :repairs) }).to eq([ { push: false, dry: false, max: 2, repairs: 1 } ] * 2)
    expect(JobRecord.sole).to have_attributes(started_by_person: "dana@example.com", dry: false)
  end

  it "works only the project GitHub has news of, and says why it started" do
    described_class.new.perform(project: "shop", because: "#31 was merged")

    expect(jobs.map { it[:project].name }).to eq(%w[shop])
    expect(JobRecord.sole).to have_attributes(started: "a change on GitHub", projects: [ a_hash_including("lines" => [ "started because #31 was merged" ]) ])
  end

  it "shows who asked only when that is text, and not too much of it" do
    described_class.new.perform(by: { "a" => 1 })
    described_class.new.perform(by: "x" * 5000)

    expect(JobRecord.order(:id).map { it.started_by_person&.length }).to eq([ nil, 200 ])
  end

  it "works one project when asked" do
    described_class.new.work(project: "shop", out:)

    expect(jobs.map { it[:project].name }).to eq(%w[shop])
  end

  it "says so when there are no projects, and doesn't pass for a job that worked" do
    Project.delete_all

    described_class.new.work(out:)

    expect(jobs).to be_empty
    expect(out.string).to include("no projects")
  end

  describe "the record it leaves" do
    let(:decision) { Decide::Decision.new([ { "name" => "puma" } ], :wait, "only 3 harness pull requests may be open at once") }
    let(:done) { Decide::Decision.new([ { "name" => "pg" } ], :refresh, "#15 is 2 commits behind main") }
    let(:unreached) { Decide::Decision.new([ { "name" => "uri" } ], :attempt, "patch, runtime") }

    before do
      allow(GemJob).to receive(:new) do |**options|
        instance_double(GemJob, worked: [ done ]).tap do |job|
          allow(job).to receive(:call) do
            raise "detection failed: could not reach the index" if options[:project].name == "blog"

            options[:out].puts "shop at abc1234: 3 gems behind, 1 can move, cooldown 7 days"
            [ done, decision, unreached ]
          end
        end
      end
    end

    it "says what started the job and what each project's turn decided" do
      described_class.new.work(out:)

      expect(JobRecord.sole).to have_attributes(started_by: "command", dry: false, state: "finished", problem: nil)
      expect(JobRecord.sole.projects.last).to include(
        "name" => "shop", "lines" => [ "shop at abc1234: 3 gems behind, 1 can move, cooldown 7 days" ],
        "decisions" => [ { "action" => "refresh", "gems" => [ "pg" ], "reason" => "#15 is 2 commits behind main", "reached" => true },
                         { "action" => "wait", "gems" => [ "puma" ], "reason" => "only 3 harness pull requests may be open at once" },
                         { "action" => "attempt", "gems" => [ "uri" ], "reason" => "patch, runtime", "reached" => false } ])
      expect(Components::JobList.summary(JobRecord.sole.projects.last)).to eq("1 refresh, 1 attempt not reached, 1 wait")
      expect(out.string).to include("shop at abc1234")
    end

    it "marks nothing as not reached in a dry job, which only decides" do
      described_class.new.work(dry: true, out:)

      expect(JobRecord.sole.projects.last["decisions"].map { it["reached"] }).to eq([ nil, nil, nil ])
    end

    it "keeps the error of a turn that failed before any run existed" do
      described_class.new.work(out:)

      expect(JobRecord.sole.projects.first).to include("name" => "blog", "error" => "RuntimeError: detection failed: could not reach the index", "decisions" => [])
      expect(Run.count).to eq(0)
    end

    it "records a job that had no projects to work" do
      Project.delete_all

      described_class.new.work(out:)

      expect(JobRecord.sole).to have_attributes(state: "finished", projects: [], problem: a_string_including("no projects"))
    end

    it "shows as not finished when its process stopped part-way" do
      record = JobRecord.start(started_by: "schedule")
      record.turn("shop").puts("detecting")

      expect(record.state).to eq("running")
      expect(record.state(now: 1.hour.from_now)).to eq("unfinished")
    end
  end

  describe "the seeds" do
    around do |example|
      was = ENV["HARNESS_PROJECTS"]
      example.run
    ensure
      ENV["HARNESS_PROJECTS"] = was
    end

    it "enrols the projects named in HARNESS_PROJECTS, and can be run again without changing them" do
      Project.delete_all
      ENV["HARNESS_PROJECTS"] = "acme/shop  acme/blog"

      load Rails.root.join("db/seeds.rb")
      Project.find_by!(name: "shop").update!(run_budget_usd: 0.5)
      load Rails.root.join("db/seeds.rb")

      expect(Project.order(:name).pluck(:name, :owner, :repo, :run_budget_usd)).to eq([ [ "blog", "acme", "blog", 2 ], [ "shop", "acme", "shop", 0.5 ] ])
    end

    it "names no project itself" do
      Project.delete_all
      ENV.delete("HARNESS_PROJECTS")

      load Rails.root.join("db/seeds.rb")

      expect(Project.count).to eq(0)
    end
  end
end

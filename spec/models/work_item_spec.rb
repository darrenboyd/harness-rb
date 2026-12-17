require "rails_helper"

RSpec.describe WorkItem do
  def candidate(name, target, tier: 1)
    { "key" => target && "shop:gem:#{name}:#{target}", "name" => name, "installed" => "1.0.0", "target" => target,
      "tier" => target && tier, "tier_reasons" => [target ? "patch, runtime" : "held by the 7-day cooldown"] }
  end

  def detection(*candidates, at: "2026-12-07T10:00:00Z")
    { "app" => "shop", "detected_at" => at, "candidates" => candidates }
  end

  it "turns each candidate with a target into a queued work item" do
    described_class.import_detection(detection(candidate("puma", "1.0.1"), candidate("prism", nil)))

    expect(described_class.pluck(:key, :state, :title)).to eq([[ "shop:gem:puma:1.0.1", "queued", "puma 1.0.0 → 1.0.1" ]])
  end

  it "creates a piece of work once, however many times it is detected" do
    2.times { described_class.import_detection(detection(candidate("puma", "1.0.1"))) }

    expect(described_class.count).to eq(1)
  end

  it "leaves the state alone when work already under way is detected again" do
    described_class.import_detection(detection(candidate("puma", "1.0.1")))
    described_class.sole.update!(state: "in_review")
    described_class.import_detection(detection(candidate("puma", "1.0.1"), at: "2026-12-08T10:00:00Z"))

    expect(described_class.sole).to have_attributes(state: "in_review", last_seen_at: Time.utc(2026, 12, 8, 10))
  end

  it "abandons queued work that is no longer detected, and queues its replacement" do
    described_class.import_detection(detection(candidate("puma", "1.0.1")))
    described_class.import_detection(detection(candidate("puma", "1.0.2")))

    expect(described_class.order(:key).pluck(:key, :state)).to eq([[ "shop:gem:puma:1.0.1", "abandoned"], ["shop:gem:puma:1.0.2", "queued" ]])
  end

  it "queues abandoned work again when it is detected again, but not work whose pull request was closed" do
    both = detection(candidate("puma", "1.0.1"), candidate("rack", "1.0.1"))
    described_class.import_detection(both)
    described_class.import_detection(detection)
    described_class.find_by!(key: "shop:gem:rack:1.0.1").update!(pull_number: 30)
    described_class.import_detection(both)

    expect(described_class.order(:key).pluck(:state, :reason)).to eq([ [ "queued", "patch, runtime" ], [ "abandoned", "no longer detected: the gem moved on, or a newer version replaced this one" ] ])
  end

  it "does not abandon work that has gone past queued" do
    described_class.import_detection(detection(candidate("puma", "1.0.1")))
    described_class.sole.update!(state: "in_review")
    described_class.import_detection(detection)

    expect(described_class.sole.state).to eq("in_review")
  end

  describe "trying parked work again" do
    before { Project.create!(name: "shop", owner: "acme", repo: "shop") }

    def parked(outcome = "broke")
      described_class.import_detection(detection(candidate("puma", "1.0.1")))
      described_class.sole.tap { Run.start("attempt", [ it ], lease: 10.minutes).finish(outcome) }.reload
    end

    it "queues it again and adds the request to its history, after the run that failed" do
      item = parked

      expect(item.retry!(now: 1.minute.from_now)).to be(true)

      expect(item.reload).to have_attributes(state: "queued", reason: a_string_including("a person asked for another try", "broke in"))
      expect(Run.history("shop")[item.key].map { it["outcome"] }).to eq(%w[broke retry])
    end

    it "puts work whose pull request is open back in review" do
      item = parked("refresh_failed")
      item.update!(pull_number: 30, pull_behind: 2)

      item.retry!

      expect(item.reload.state).to eq("in_review")
    end

    it "keeps every request, so a second failure can be tried again too" do
      item = parked
      item.runs.sole.update!(finished_at: 3.hours.ago)
      item.retry!(now: 2.hours.ago)
      Run.start("attempt", [ item ], lease: 10.minutes).tap { it.finish("broke") }.update!(finished_at: 1.hour.ago)
      item.reload.retry!

      expect(Run.history("shop")[item.key].map { it["outcome"] }).to eq(%w[broke retry broke retry])
    end

    it "does nothing for work that was only reported, or isn't parked" do
      described_class.import_detection(detection(candidate("rails", "8.1.5", tier: 3), candidate("puma", "1.0.1")))

      expect(described_class.all.map(&:retry!)).to eq([ false, false ])
      expect(described_class.pluck(:retries, :state)).to contain_exactly([ [], "needs_human" ], [ [], "queued" ])
    end
  end

  it "abandons tier 3 work that is no longer detected, but not work a run parked" do
    Project.create!(name: "shop", owner: "acme", repo: "shop")
    described_class.import_detection(detection(candidate("rails", "8.1.5", tier: 3), candidate("puma", "1.0.1")))
    Run.start("attempt", [ described_class.find_by!(key: "shop:gem:puma:1.0.1") ], lease: 10.minutes).finish("broke")
    described_class.import_detection(detection)

    expect(described_class.order(:key).pluck(:key, :state)).to eq([ [ "shop:gem:puma:1.0.1", "needs_human" ], [ "shop:gem:rails:8.1.5", "abandoned" ] ])
  end

  it "sends tier 3 straight to a person" do
    described_class.import_detection(detection(candidate("rails", "8.1.5", tier: 3)))

    expect(described_class.sole.state).to eq("needs_human")
  end

  describe ".sync_pulls" do
    def pull(number, state, *keys, behind: nil)
      { number:, state:, keys:, behind:, url: "https://github.com/acme/shop/pull/#{number}" }
    end

    it "moves work to match its pull request" do
      described_class.import_detection(detection(candidate("puma", "1.0.1"), candidate("rack", "1.0.1"), candidate("pg", "1.0.1")))
      described_class.sync_pulls("shop", [ pull(30, "open", "shop:gem:puma:1.0.1", behind: 2), pull(31, "merged", "shop:gem:rack:1.0.1") ])

      expect(described_class.order(:key).pluck(:key, :state, :pull_number, :pull_behind)).to eq([
        [ "shop:gem:pg:1.0.1", "queued", nil, nil ], [ "shop:gem:puma:1.0.1", "in_review", 30, 2 ], [ "shop:gem:rack:1.0.1", "merged", 31, nil ]
      ])
    end

    it "keeps how far behind a pull request was when that wasn't asked" do
      described_class.sync_pulls("shop", [ pull(30, "open", "shop:gem:puma:1.0.1", behind: 2) ])
      described_class.sync_pulls("shop", [ pull(30, "open", "shop:gem:puma:1.0.1").except(:behind) ])

      expect(described_class.sole.pull_behind).to eq(2)
    end

    it "leaves parked work parked while its pull request is open, and finishes it when merged" do
      item = described_class.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", title: "puma", state: "needs_human")
      described_class.sync_pulls("shop", [ pull(30, "open", item.key, behind: 1) ])
      expect(item.reload).to have_attributes(state: "needs_human", pull_number: 30)

      described_class.sync_pulls("shop", [ pull(30, "merged", item.key) ])
      expect(item.reload.state).to eq("merged")
    end

    it "abandons work whose pull request a person closed, and says why" do
      described_class.import_detection(detection(candidate("puma", "1.0.1")))
      described_class.sync_pulls("shop", [ pull(30, "closed", "shop:gem:puma:1.0.1") ])

      expect(described_class.sole).to have_attributes(state: "abandoned", reason: "#30 was closed without merging")
    end

    it "says so when it was the harness that closed the pull request, because main already had it" do
      described_class.sync_pulls("shop", [ pull(30, "closed", "shop:gem:puma:1.0.1").merge(closed_by_harness: true) ])

      expect(described_class.sole).to have_attributes(state: "abandoned", reason: "#30 was closed by the harness: main already had what it proposed")
    end

    it "goes by the merged pull request when an earlier one for the same work was closed" do
      described_class.sync_pulls("shop", [ pull(26, "closed", "shop:gem:rack:1.0.1"), pull(27, "merged", "shop:gem:rack:1.0.1") ])

      expect(described_class.sole).to have_attributes(state: "merged", pull_number: 27)
    end

    describe "work another pull request does too" do
      let(:item) { described_class.find_by!(key: "shop:gem:phlex-rails:3.0.0") }
      let(:phlex) { pull(31, "open", "shop:gem:phlex:3.0.0", behind: 0).merge(moved_to: { "phlex" => "3.0.0", "phlex-rails" => "3.0.0" }) }

      before do
        described_class.import_detection(detection(candidate("phlex", "3.0.0"), candidate("phlex-rails", "3.0.0")))
        described_class.sync_pulls("shop", [ phlex ])
      end

      it "is in review with it, and merged with it" do
        expect(item).to have_attributes(state: "in_review", pull_number: 31, reason: "#31 moves it too")

        described_class.sync_pulls("shop", [ phlex.merge(state: "merged") ])
        expect(item.reload.state).to eq("merged")
      end

      it "is queued again when that is closed, or no longer moves it" do
        described_class.sync_pulls("shop", [ phlex.merge(state: "closed") ])
        expect(item.reload).to have_attributes(state: "queued", pull_number: nil, reason: "#31 was to move it too, and was closed without merging")

        described_class.sync_pulls("shop", [ phlex ])
        described_class.sync_pulls("shop", [ phlex.merge(moved_to: { "phlex" => "3.0.0" }) ])
        expect(item.reload).to have_attributes(state: "queued", reason: "#31 was to move it too, and no longer does")
      end

      it "stays queued when it isn't moved far enough, and parked work stays parked" do
        described_class.import_detection(detection(candidate("uri", "1.2.0"), candidate("rack", "2.0.0")))
        described_class.find_by!(key: "shop:gem:rack:2.0.0").update!(state: "needs_human")
        described_class.sync_pulls("shop", [ phlex.merge(moved_to: { "uri" => "1.1.0", "rack" => "2.0.0" }) ])

        expect(described_class.where("key LIKE '%uri%' OR key LIKE '%rack%'").order(:key).pluck(:state)).to eq(%w[needs_human queued])
      end
    end

    it "adds work it has never seen, proposed before the table existed" do
      described_class.sync_pulls("shop", [ pull(28, "merged", "shop:gem:bootsnap:1.24.1") ])

      expect(described_class.sole).to have_attributes(project: "shop", job_type: "gem_upgrade", title: "bootsnap → 1.24.1", state: "merged")
    end
  end
end

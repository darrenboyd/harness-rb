require "rails_helper"

RSpec.describe GemJob do
  KEY = "shop:gem:puma:1.0.1".freeze

  let(:detection_path) { "tmp/spec-detection.json" }
  let(:candidates) { [ candidate("puma") ] }
  let(:pulls) { [] }
  let(:output) { StringIO.new }
  let(:commands) { [] }       # every script the job ran
  let(:states_seen) { [] }    # the work's state while the attempt was running
  let(:repos_named) { [] }    # the repo each script was told to work on
  let(:cleaned) { [] }        # the runs whose containers were removed
  # What each script prints and whether it succeeded. %{id} is the run's name, which the job chose.
  let(:answers) { { "playbooks/gems/attempt" => [ "%{id}  clean  (tier 1, no model)\n", true ], "gate/propose" => [ "opened https://example/pull/40\n", true ] } }

  def candidate(name, tier: 1)
    { "key" => "shop:gem:#{name}:1.0.1", "name" => name, "installed" => "1.0.0", "target" => "1.0.1", "tier" => tier,
      "tier_reasons" => [ "patch, runtime" ], "advisories" => [] }
  end

  def job(**options)
    shell = lambda do |*command, env: {}|
      commands << command
      repos_named << env["HARNESS_REPO"]
      states_seen.concat(WorkItem.pluck(:state)) if command.first == "playbooks/gems/attempt"
      next [ "shop at abc1234\n-> #{detection_path}\n", true ] if command.first == "playbooks/gems/detect" && !answers.key?("playbooks/gems/detect")

      text, *rest = answers.fetch(command.first)
      [ format(text, id: env["HARNESS_RUN_ID"]), *rest ]
    end
    described_class.new(project: options.delete(:project) || project, shell:, cleanup: ->(record) { cleaned << record }, pulls: -> { pulls }, out: output, **options)
  end

  let!(:project) { Project.create!(name: "shop", owner: "acme", repo: "shop", monthly_budget_usd: 10, run_budget_usd: 2) }

  # Write what detection found. Called again by an example that adds a candidate.
  def detect
    Rails.root.join(detection_path).write({ "app" => "shop", "detected_at" => "2026-12-07T10:00:00Z", "candidates" => candidates }.to_json)
  end

  before { detect }

  after do
    Rails.root.join(detection_path).delete
    KillSwitch.release
  end

  it "decides without doing anything on a dry run" do
    job(dry: true).call

    expect(commands.map(&:first)).to eq([ "playbooks/gems/detect" ])
    expect(WorkItem.sole.state).to eq("queued")
    expect(Run.count).to eq(0)
  end

  it "says so when detection is killed at its time limit, and starts nothing" do
    answers["playbooks/gems/detect"] = [ "", false, true ]

    expect { job(push: true).call }.to raise_error(/detection was killed at its time limit of 10 minutes. It printed nothing/)
    expect(Run.count).to eq(0)
  end

  it "says what detection printed when it fails" do
    answers["playbooks/gems/detect"] = [ "clone failed:\nfatal: unable to access\n", false, false ]

    expect { job(push: true).call }.to raise_error(/detection failed: clone failed:\nfatal: unable to access/)
  end

  it "shows the work as running while it is attempted, then in review once proposed" do
    job(push: true).call

    expect(states_seen).to eq([ "running" ])
    run = Run.sole
    expect(run.record).to match(/\Aa\d{8}-\d{6}\z/)
    expect(commands.last).to eq([ "gate/propose", run.record_path.to_s, "--push" ])
    expect(WorkItem.sole).to have_attributes(state: "in_review", reason: "proposed in #{run.record}")
    expect(run).to have_attributes(kind: "attempt", project: "shop", state: "finished", outcome: "proposed", work_items: [ WorkItem.sole ])
  end

  it "records each step of the run as it happens" do
    job(push: true).call

    expect(Run.sole.events.pluck(:kind)).to eq(%w[started step step_ended step step_ended finished])
    expect(Run.sole.events.pluck(:summary)).to include(a_string_matching(/\Aplaybooks\/gems\/attempt .* \(limit 25 minutes\)\z/), a_string_matching(/\Agate\/propose ended normally after \d+ s\z/))
  end

  it "puts the work back in the queue when it wasn't allowed to push" do
    job.call

    expect(WorkItem.sole.state).to eq("queued")
    expect(Run.sole.outcome).to eq("ready")
  end

  it "queues work bundler wouldn't move, and doesn't ask again the next day" do
    answers["playbooks/gems/attempt"] = [ "%{id}  not_moved\n", true ]
    2.times { job(push: true).call }

    expect(WorkItem.sole.state).to eq("queued")
    expect(Run.pluck(:outcome)).to eq([ "not_moved" ])
  end

  it "hands a broken upgrade to an agent, as a second run" do
    answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
    answers["playbooks/gems/repair"] = [ "%{id}  exit 0\n", true ]
    job(push: true).call

    attempt, repair = Run.order(:id).to_a
    expect([ attempt.kind, attempt.outcome, repair.kind, repair.outcome ]).to eq(%w[attempt broke repair proposed])
    expect(repair.record).to start_with("r")
    expect(commands).to include([ "playbooks/gems/repair", attempt.record_path.to_s ], [ "gate/propose", repair.record_path.to_s, "--push" ])
    expect(WorkItem.sole.state).to eq("in_review")
  end

  it "gives the agent an allowance, and counts the whole of it when the agent leaves no cost figure" do
    answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
    answers["playbooks/gems/repair"] = [ "", false, true ] # killed by its time limit
    job(push: true).call

    expect(Run.order(:id).pluck(:kind, :outcome, :budget_usd, :cost_usd)).to eq([ [ "attempt", "broke", 0, 0 ], [ "repair", "timed_out", 2, 2 ] ])
    expect(Budget.committed("shop")).to eq(2)
  end

  it "doesn't start an agent it can't afford, and tries the work again when there is room" do
    answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
    answers["playbooks/gems/repair"] = [ "%{id}  exit 0\n", true ]
    project.update!(monthly_budget_usd: 1)
    job(push: true).call

    expect(commands.map(&:first)).not_to include("playbooks/gems/repair")
    expect(Run.sole.outcome).to eq("over_budget")
    expect(WorkItem.sole.state).to eq("queued")
    expect(output.string).to include("shop's monthly budget is $1.00, $0.00 is committed, and this run may spend up to $2.00")

    project.update!(monthly_budget_usd: 10)
    job(push: true).call
    expect(Run.order(:id).pluck(:kind, :outcome)).to eq([ %w[attempt over_budget], %w[attempt broke], %w[repair proposed] ])
  end

  it "parks a broken upgrade for a person when no repairs are allowed, and leaves it parked" do
    answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
    2.times { job(push: true, repairs: 0).call }

    expect(WorkItem.sole).to have_attributes(state: "needs_human", reason: "broke in #{Run.sole.record}")
    expect(Run.count).to eq(1)
  end

  it "parks work the trusted side refuses to propose" do
    answers["gate/propose"] = [ "refusing to propose: the guards failed\n", false ]
    job(push: true).call

    expect(WorkItem.sole.state).to eq("needs_human")
    expect(Run.sole.outcome).to eq("refused")
  end

  it "stops when main is already failing, and leaves the work queued" do
    candidates << candidate("rack")
    detect
    answers["playbooks/gems/attempt"] = [ "%{id}  base_broken\n", true ]
    job(push: true).call

    expect(commands.count { it.first == "playbooks/gems/attempt" }).to eq(1)
    expect(WorkItem.pluck(:state).uniq).to eq([ "queued" ])
    expect(Run.sole.outcome).to eq("base_broken")
  end

  it "parks work whose attempt hit its time limit" do
    answers["playbooks/gems/attempt"] = [ "", false, true ]
    job(push: true).call

    expect(Run.sole.outcome).to eq("timed_out")
    expect(WorkItem.sole.state).to eq("needs_human")
    expect(commands.map(&:first)).not_to include("gate/propose")
  end

  it "does nothing at all while the kill switch is on" do
    KillSwitch.engage("testing")
    job(push: true).call

    expect(commands).to be_empty
    expect(output.string).to include("stopped: testing")
  end

  it "stops between pieces of work when the kill switch is set during a run" do
    candidates << candidate("rack")
    detect
    answers["gate/propose"] = [ "opened https://example/pull/40\n", true ]
    allow(KillSwitch).to receive_messages(reason: "testing")
    allow(KillSwitch).to receive(:on?).and_return(false, false, true)
    job(push: true).call

    expect(Run.count).to eq(1)
    expect(output.string).to include("stopped: testing")
  end

  it "says which decisions it started work on, so the rest can be told apart" do
    candidates << candidate("rack")
    detect
    gem_job = job(max: 1)
    decisions = gem_job.call

    expect(decisions.map { [ it.names, it.action ] }).to eq([ [ [ "puma" ], :attempt ], [ [ "rack" ], :attempt ] ])
    expect(gem_job.worked.map(&:names)).to eq([ [ "puma" ] ])
  end

  it "leaves the project alone while another run holds it" do
    other = WorkItem.create!(key: "shop:gem:pg:1.0.1", project: "shop", job_type: "gem_upgrade", title: "pg")
    Run.start("attempt", [ other ], lease: 10.minutes)
    job(push: true).call

    expect(commands).to be_empty
    expect(output.string).to include("is working on shop until")
  end

  it "clears away a run that died, removes what it left, and tries its work again" do
    job(dry: true).call # so the work item exists
    dead = Run.start("attempt", [ WorkItem.sole ], lease: 10.minutes)
    dead.update!(lease_expires_at: 1.minute.ago)
    job(push: true).call

    expect(cleaned).to eq([ dead.record ])
    expect(Run.order(:id).pluck(:outcome)).to eq(%w[died proposed])
    expect(WorkItem.sole.state).to eq("in_review")
  end

  context "with a second project" do
    let(:blog) { Project.create!(name: "blog", owner: "acme", repo: "blog") }

    before do
      Rails.root.join(detection_path).write({ "app" => "blog", "detected_at" => "2026-12-07T10:00:00Z",
                                              "candidates" => [ candidate("puma").merge("key" => "blog:gem:puma:1.0.1") ] }.to_json)
    end

    it "tells every script which repo, and keeps the same gem as separate work" do
      WorkItem.create!(key: KEY, project: "shop", job_type: "gem_upgrade", title: "puma 1.0.0 → 1.0.1")
      job(project: blog, push: true).call

      expect(repos_named.uniq).to eq([ "acme/blog" ])
      expect(WorkItem.order(:key).pluck(:key, :state)).to eq([ [ "blog:gem:puma:1.0.1", "in_review" ], [ KEY, "queued" ] ])
      expect(Run.sole.project).to eq("blog")
    end

    it "works on one project while a run holds the other" do
      hits_item = WorkItem.create!(key: KEY, project: "shop", job_type: "gem_upgrade", title: "puma 1.0.0 → 1.0.1")
      Run.start("attempt", [ hits_item ], lease: 10.minutes)
      job(project: blog, push: true).call

      expect(Run.where(project: "blog").sole.outcome).to eq("proposed")
      expect(Run.live.pluck(:project)).to eq([ "shop" ])
    end
  end

  context "when an open pull request proposes a version that a newer one has overtaken" do
    let(:candidates) { [ candidate("puma") ] }
    let(:pulls) { [ { number: 30, state: "open", keys: [ "shop:gem:puma:1.0.0" ], moves: [ "puma" ], behind: 0, head: "abc", harness_head: "abc", url: "https://example/pull/30" } ] }
    let(:closed) { [] }
    let(:close) { ->(pull) { closed << [ pull[:number], pull[:newer] ]; [ :closed ] } }

    it "closes it, saying which version is out, and attempts the newer one in the same job" do
      job(push: true, close:).call

      expect(closed).to eq([ [ 30, [ "puma 1.0.1" ] ] ])
      expect(output.string).to include("#30 closed: a newer version is out (puma 1.0.1)")
      expect(output.string).not_to include("a person should close it")
      expect(commands.map(&:first)).to include("playbooks/gems/attempt", "gate/propose")
      expect(Run.sole).to have_attributes(kind: "attempt", outcome: "proposed")
    end

    it "doesn't attempt the newer one when the older pull request couldn't be closed" do
      [ ->(_) { [ :left, "its branch isn't as the harness left it" ] }, ->(_) { raise "GitHub PATCH: 502" } ].each do |refusing|
        commands.clear
        decisions = job(push: true, close: refusing).call

        expect(commands.map(&:first)).not_to include("playbooks/gems/attempt")
        expect(decisions.last).to have_attributes(action: :wait, reason: "the pull request for its older version wasn't closed, so this waits")
      end
      expect(Run.count).to eq(0)
    end

    it "leaves it open when the job has no work left to give its newer version" do
      decisions = job(push: true, close:, max: 0).call

      expect(closed).to be_empty
      expect(decisions.map(&:action)).to eq([ :skip ])
      expect(Run.count).to eq(0)
    end

    it "closes nothing without push, and still tries the newer one without proposing it" do
      job(close:).call

      expect(closed).to be_empty
      expect(output.string).to include("#30 would be closed")
      expect(Run.sole.outcome).to eq("ready")
    end
  end

  context "when the work is routine" do
    let(:candidates) { [ candidate("puma").merge("routine" => true), candidate("uri").merge("routine" => true) ] }

    it "attempts it all as one run and proposes one pull request" do
      job(push: true).call

      expect(commands.select { it.first == "playbooks/gems/attempt" }).to eq([ [ "playbooks/gems/attempt", detection_path, "--batch", "puma", "uri" ] ])
      expect(Run.sole).to have_attributes(kind: "attempt", outcome: "proposed")
      expect(WorkItem.pluck(:state)).to eq(%w[in_review in_review])
    end

    it "never hands a batch that broke to an agent, and puts its gems back in the queue" do
      answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
      job(push: true).call

      expect(commands.map(&:first)).not_to include("playbooks/gems/repair", "gate/propose")
      expect(Run.sole).to have_attributes(kind: "attempt", outcome: "batch_broke")
      expect(WorkItem.pluck(:state)).to eq(%w[queued queued])
      expect(output.string).to include("no model repairs a batch")
    end

    it "tries the gems of a batch that broke one at a time the next day, each handled as a single gem is" do
      answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
      job(push: true).call
      commands.clear
      answers["playbooks/gems/attempt"] = [ "%{id}  clean  (tier 1, no model)\n", true ]
      job(push: true).call

      expect(commands.select { it.first == "playbooks/gems/attempt" }.map { it.drop(2) }).to eq([ %w[puma], %w[uri] ]) # and no --batch
      expect(Run.order(:id).pluck(:outcome)).to eq(%w[batch_broke proposed proposed])
    end

    context "and the project's batch is already open" do
      let(:candidates) { [ candidate("puma").merge("routine" => true), candidate("uri").merge("routine" => true) ] }
      let(:pulls) { [ { number: 34, state: "open", keys: [ KEY ], moves: [ "puma" ], behind: 0, head: "abc", harness_head: "abc", batch: true, url: "https://example/pull/34" } ] }

      it "does the batch again with the new gem, in the same pull request" do
        answers["gate/propose"] = [ "refreshed https://example/pull/34 onto main at abc1234\n", true ]
        job(push: true).call

        expect(commands.last(2)).to eq([ [ "playbooks/gems/attempt", detection_path, "--batch", "puma", "uri" ], [ "gate/propose", Run.sole.record_path.to_s, "--refresh", "34", "--push" ] ])
        expect(Run.sole).to have_attributes(kind: "refresh", outcome: "refreshed")
      end

      it "leaves the open batch as it is when the new gem breaks it, and queues the new gem to be tried alone" do
        answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
        job(push: true).call

        expect(commands.map(&:first)).not_to include("playbooks/gems/repair", "gate/propose")
        expect(Run.sole.outcome).to eq("batch_broke")
        expect(WorkItem.order(:key).pluck(:key, :state)).to eq([ [ KEY, "in_review" ], [ "shop:gem:uri:1.0.1", "queued" ] ])
      end
    end

    context "and the open batch is behind main with nothing new to include" do
      let(:candidates) { [ candidate("puma").merge("routine" => true) ] }
      let(:pulls) { [ { number: 34, state: "open", keys: [ KEY ], moves: [ "puma" ], behind: 2, head: "abc", harness_head: "abc", batch: true, url: "https://example/pull/34" } ] }

      it "parks it for a person when it can't be done again, with no agent" do
        answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
        job(push: true).call

        expect(commands.map(&:first)).not_to include("playbooks/gems/repair")
        expect(Run.sole.outcome).to eq("refresh_failed")
        expect(WorkItem.sole.state).to eq("needs_human")
      end
    end
  end

  context "when an open pull request is behind main" do
    let(:pulls) { [ { number: 34, state: "open", keys: [ KEY ], moves: [ "puma" ], behind: 2, head: "abc", harness_head: "abc", url: "https://example/pull/34" } ] }

    it "refreshes it" do
      answers["gate/propose"] = [ "refreshed https://example/pull/34 onto main at abc1234\n", true ]
      job(push: true).call

      expect(commands.last).to eq([ "gate/propose", Run.sole.record_path.to_s, "--refresh", "34", "--push" ])
      expect(Run.sole).to have_attributes(kind: "refresh", outcome: "refreshed")
      expect(WorkItem.sole).to have_attributes(state: "in_review", pull_number: 34)
    end

    it "parks it for a person when the work can't be done again" do
      answers["playbooks/gems/attempt"] = [ "%{id}  broke\n", true ]
      job(push: true, repairs: 0).call

      expect(Run.sole.outcome).to eq("refresh_failed")
      expect(WorkItem.sole.state).to eq("needs_human")
    end
  end

  context "when an open pull request is behind main and nothing main changed can affect it" do
    let(:candidates) { [ candidate("puma"), candidate("rack"), candidate("uri") ] }
    let(:pulls) do
      [ { number: 34, state: "open", keys: [ KEY ], moves: [ "puma" ], behind: 2, head: "abc", harness_head: "abc", main: "fed9876543", unaffected: true,
          url: "https://example/pull/34" } ]
    end
    let(:updated) { [] }
    let(:result) { [ :updated, "0123456789" ] }
    let(:update) { ->(pull) { updated << pull[:number]; result } }

    it "brings it up to date without a run, and still does its two pieces of work" do
      decisions = job(push: true, update:).tap(&:call)

      expect(updated).to eq([ 34 ])
      expect(output.string).to include("#34 brought up to date with main at fed9876: its branch is now at 0123456")
      expect(Run.pluck(:kind)).to eq(%w[attempt attempt])
      expect(WorkItem.find_by!(key: KEY)).to have_attributes(state: "in_review", pull_number: 34)
      expect(decisions.worked.map(&:action)).to eq(%i[update attempt attempt])
    end

    it "redoes the work when it no longer merges cleanly" do
      answers["gate/propose"] = [ "refreshed https://example/pull/34 onto main at abc1234\n", true ]
      decisions = job(push: true, update:, max: 1).tap { result.replace([ :conflict ]) }.call

      expect(decisions.first).to have_attributes(action: :refresh, reason: "#34 no longer merges cleanly with main; doing it again on the new main")
      expect(Run.sole).to have_attributes(kind: "refresh", outcome: "refreshed")
    end

    it "leaves it and carries on when it isn't as it was, or GitHub refuses" do
      result.replace([ :left, "its branch isn't as the harness left it" ])
      decisions = job(push: true, update:, max: 1).call
      expect(decisions.first).to have_attributes(action: :update, reason: "#34 wasn't brought up to date: its branch isn't as the harness left it")

      decisions = job(push: true, update: ->(_) { raise "GitHub POST /merges: 502 Bad Gateway" }, max: 1).call
      expect(decisions.first.reason).to eq("#34 couldn't be brought up to date: GitHub POST /merges: 502 Bad Gateway")
      expect(Run.pluck(:kind)).to eq(%w[attempt attempt])
    end

    context "and another has been overtaken by main" do
      let(:candidates) { [ candidate("puma") ] }
      let(:closed) { [] }
      let(:close) { ->(pull) { closed << pull[:number]; [ :closed ] } }

      before do
        pulls << { number: 30, state: "open", keys: [ "shop:gem:rack:1.0.0" ], moves: [ "rack" ], behind: 4, head: "abc", harness_head: "abc", on_main: [ "rack 1.0.1" ],
                   url: "https://example/pull/30" }
      end

      it "closes it, without a run and without calling it something for a person to close" do
        decisions = job(push: true, update:, close:).tap(&:call)

        expect(closed).to eq([ 30 ])
        expect(output.string).to include("#30 closed: main already has what it proposes")
        expect(output.string).not_to include("a person should close it")
        expect(decisions.worked.map(&:action)).to eq(%i[close update])
        expect(Run.count).to eq(0)
      end

      it "says so and carries on when it can't be closed" do
        decisions = job(push: true, update:, close: ->(_) { [ :left, "its branch isn't as the harness left it" ] }).call
        expect(decisions.first).to have_attributes(action: :close, reason: "#30 wasn't closed: its branch isn't as the harness left it")

        decisions = job(push: true, update:, close: ->(_) { raise "GitHub PATCH: 502" }).call
        expect(decisions.first.reason).to eq("#30 couldn't be closed: GitHub PATCH: 502")
        expect(updated).to eq([ 34, 34 ])
      end

      it "closes nothing on a dry run or without push" do
        job(dry: true, update:, close:).call
        job(update:, close:).call

        expect(closed).to be_empty
        expect(output.string).to include("#30 would be closed")
      end
    end

    it "changes nothing on GitHub on a dry run, without push, or when stopped" do
      job(dry: true, update:).call
      job(update:, max: 0).call
      expect(output.string).to include("#34 would be brought up to date")
      allow(KillSwitch).to receive_messages(on?: false, reason: "testing")
      allow(KillSwitch).to receive(:on?).and_return(false, true)
      job(push: true, update:, max: 0).call

      expect(updated).to be_empty
    end
  end
end

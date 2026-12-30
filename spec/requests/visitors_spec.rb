require "rails_helper"

# The pages are open to anyone. These two tests are what keeps that safe: a page is private until
# it says otherwise, and a public page shows a visitor nothing that names a real project or person.
RSpec.describe "A visitor, who hasn't signed in", signed_out: true do
  # Every page a visitor may read. A page added to the app is private until it is added here
  # and its controller says open_to_visitors.
  OPEN = %w[home#show detectors#show dispatchers#show workers#show gates#show track_records#show work_items#index work_items#show
            sessions#new rails/health#show].freeze
  MARK = "zzcanary"

  # The link in the note is a setting. A developer's own shell may have it set, and to a site
  # these tests say a visitor is never sent to: each test starts without it and sets what it needs.
  around do |example|
    was = ENV.delete("HARNESS_ABOUT_URL")
    example.run
  ensure
    was ? ENV["HARNESS_ABOUT_URL"] = was : ENV.delete("HARNESS_ABOUT_URL")
  end

  let!(:project) { Project.create!(name: "#{MARK}-app", owner: "#{MARK}-owner", repo: "#{MARK}-repo", public_name: "library") }
  let!(:item) do
    WorkItem.create!(key: "#{MARK}-app:gem:puma:1.0.1", project: project.name, job_type: "gem_upgrade", state: "queued", tier: 1, title: "puma 1.0.0 → 1.0.1",
                     reason: "patch, runtime", last_seen_at: 1.hour.ago, created_at: 3.days.ago, pull_number: 7, pull_url: "https://github.com/#{MARK}-owner/#{MARK}-repo/pull/7",
                     facts: { "name" => "puma", "tier_reasons" => [ "patch, runtime" ], "distance" => "patch", "groups" => [ "default" ], "advisories" => [ { "id" => "GHSA-x", "title" => "A hole" } ] })
  end
  let!(:run) do
    Run.start("attempt", [ item ], lease: 10.minutes).tap do |run|
      run.finish("refused", detail: "refusing: #{MARK}-detail in app/models/#{MARK}.rb")
      run.update!(pushed_commit: "abc1234", ci_state: "failed", ci_read_at: 1.minute.ago, ci_checks: [ { "name" => "#{MARK}-check", "result" => "failure" } ])
    end
  end
  let!(:job) do
    JobRecord.start(started_by: "page", person: "#{MARK}@example.com", now: 2.days.ago).tap do |record|
      turn = record.turn(project.name)
      turn.puts "#{MARK}-line from the job"
      turn.decided([ Decide::Decision.new([ { "name" => "puma" } ], :attempt, "patch, runtime") ])
      turn.failed("RuntimeError: #{MARK}-error at /srv/#{MARK}")
      record.finish(problem: "#{MARK}-problem")
    end
  end

  before do
    item.reload.retry!(by: "#{MARK}@example.com")
    Proposal.create!(project: project.name, number: 7, url: "https://github.com/#{MARK}-owner/#{MARK}-repo/pull/7", title: "Update puma", state: "merged", edited: false,
                     opened_at: 3.days.ago, merged_at: 1.day.ago, problem_found_by: "person", problem: "#{MARK}-note", problem_person: "#{MARK}@example.com", problem_at: 1.hour.ago)
    KillSwitch.engage("#{MARK}-reason")
  end

  after { KillSwitch.release }

  def routes
    Rails.application.routes.routes.filter_map do |route|
      controller, action = route.defaults.values_at(:controller, :action)
      next if controller.nil? || controller.start_with?("rails/", "active_storage/", "action_mailbox/", "turbo/") && controller != "rails/health"
      next if route.defaults[:world] # the same pages over the sample database: spec/requests/samples_spec.rb

      path = route.path.spec.to_s.sub("(.:format)", "").gsub(":id", item.id.to_s).gsub(":proposal_id", Proposal.sole.id.to_s).gsub(":work_item_id", item.id.to_s)
      path = path.sub(item.id.to_s, run.id.to_s) if controller == "runs"
      path = path.sub(item.id.to_s, job.id.to_s) if controller == "jobs" && action == "show"
      [ "#{controller}##{action}", route.verb.downcase.to_sym, path ]
    end
  end

  it "can read only the pages that are open, and every other page sends them to sign in" do
    answered = routes.select { |_, verb, _| verb == :get }.select do |_name, _verb, path|
      get path
      response.status == 200
    end

    expect(answered.map(&:first)).to match_array(OPEN)
    expect(routes.select { |_, verb, _| verb == :get }.size).to be > OPEN.size # there are private pages, and they were asked for
  end

  it "can change nothing: every request that isn't a read is refused, and nothing is queued or altered" do
    changing = routes.reject { |name, verb, _| verb == :get || name == "sessions#create" }
    expect(changing).not_to be_empty

    expect do
      changing.each do |_name, verb, path|
        public_send(verb, path, params: { problem: "x" })
        expect(response).to redirect_to(new_session_path)
      end
    end.not_to have_enqueued_job
    expect(item.reload.retries.size).to eq(1)
    expect(Proposal.sole.problem).to eq("#{MARK}-note")
    expect(KillSwitch.on?).to be(true)
  end

  it "is shown no real project name, link out, person or typed text on any open page, and no button" do
    pages = routes.select { |name, verb, _| verb == :get && OPEN.include?(name) && !name.start_with?("sessions", "rails/") }
    expect(pages.size).to eq(OPEN.size - 2)

    pages.each do |name, _verb, path|
      get path
      expect(response.body).not_to include(MARK), "#{name} shows a visitor something private: #{response.body[/.{60}#{MARK}.{40}/m]}"
      expect(response.body).not_to include("github.com", "<form", "<button"), "#{name} gives a visitor a link out or a button"
      expect(response.body).to include("Sign in")
    end

    get work_path
    expect(response.body).to include("library", "puma 1.0.0 → 1.0.1", "a person asked for another try")
    get track_record_path
    expect(response.body).to include("A person recorded a problem")
  end

  it "sees a project with no public name as a number" do
    project.update!(public_name: nil)

    get work_path

    expect(response.body).to include("project #{project.id}")
    expect(response.body).not_to include(MARK)
  end

  describe "the note at the top of each page" do
    it "says what this is and what is left out, on every open page, and links to where it is explained" do
      ENV["HARNESS_ABOUT_URL"] = "https://example.com/the-guide"

      [ root_path, detector_path, work_path, work_item_path(item) ].each do |path|
        get path
        expect(response.body).to include("You are reading a working harness", "appear under other names", 'href="https://example.com/the-guide"')
      end
      expect(response.body).not_to include("Needs you")
    end

    it "has no link when there is nowhere to send them" do
      get root_path

      expect(response.body).to include("You are reading a working harness", "Waiting for a person")
      expect(response.body).not_to include("How it is built")
    end
  end
end

RSpec.describe "A person, who has signed in" do
  it "still sees the real names, the links and the buttons" do
    Project.create!(name: "shop", owner: "acme", repo: "shop", public_name: "library")
    item = WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", state: "queued", tier: 1, title: "puma 1.0.0 → 1.0.1",
                            pull_number: 7, pull_url: "https://github.com/acme/shop/pull/7", last_seen_at: 1.hour.ago)
    Run.start("attempt", [ item ], lease: 10.minutes).finish("refused")

    get work_path

    expect(response.body).to include(">shop<", "https://github.com/acme/shop/pull/7", "Try again", "dana@example.com")
    expect(response.body).not_to include("library", "You are reading a working harness")
  end
end

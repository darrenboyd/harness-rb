# frozen_string_literal: true

# What a project's own CI said about one commit, as GitHub has it. The worker's results are a
# claim, made in a container that had just run whatever the change brought in. This is the
# evidence: the same checks, on a machine no worker can reach, on the exact commit pushed.
#
#   passed        everything that ran is fine
#   failed        something failed
#   inconclusive  nothing failed, but something was cancelled, went stale or waits for a person
#   running       something hasn't finished
#   none          nothing has run. Not a pass: there is no evidence either way.
#
# CI reports to GitHub in one of two ways, and a repo may use both: check runs (GitHub Actions and
# most services) and commit statuses (older ones).
module HarnessCI
  PERMISSIONS = { checks: "read", statuses: "read" }.freeze
  GOOD = %w[success neutral skipped].freeze
  BAD = %w[failure timed_out startup_failure error].freeze

  # The App hasn't been given the permissions above on this repo.
  NotAllowed = Class.new(StandardError)

  module_function

  # A way to ask about commits of one repo, with one token.
  def reader(app, owner:, repo:)
    token = allowed { app.token_for(owner:, repo:, permissions: PERMISSIONS).value }
    ->(sha) { allowed { read(->(path) { app.request(:get, "/repos/#{owner}/#{repo}/commits/#{sha}/#{path}", auth: token) }) } }
  end

  # Returns [state, [{ "name", "result", "url" }]].
  def read(get)
    checks = get.("check-runs?per_page=100").fetch("check_runs").map do |c|
      { "name" => c["name"], "result" => c["status"] == "completed" ? c["conclusion"] : "running", "url" => c["html_url"] }
    end
    checks += get.("status?per_page=100").fetch("statuses").map do |s|
      { "name" => s["context"], "result" => s["state"] == "pending" ? "running" : s["state"], "url" => s["target_url"] }
    end
    # A job that waits for another isn't listed until that one ends, but its suite is still open.
    # A suite with no runs belongs to an App that had nothing to do, and stays open for good.
    open = checks.any? && get.("check-suites?per_page=100").fetch("check_suites").any? { |s| s["latest_check_runs_count"].to_i.positive? && s["status"] != "completed" }
    [state(checks.map { |c| c["result"] }, open:), checks.sort_by { |c| c["name"].to_s }]
  end

  def state(results, open: false)
    return "failed" if results.any? { |r| BAD.include?(r) } # whatever the rest say
    return "running" if open || results.include?("running")
    return "inconclusive" unless results.all? { |r| GOOD.include?(r) }
    results.include?("success") ? "passed" : "none" # all skipped is nothing run
  end

  def allowed
    yield
  rescue GithubApp::Error => e
    raise unless [403, 422].include?(e.status) # 422: asking for a token with more than the App has
    raise NotAllowed, "the GitHub App may not read checks and commit statuses (guides/github-app.md)"
  end
end

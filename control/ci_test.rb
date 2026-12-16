# frozen_string_literal: true

#   ruby control/ci_test.rb

require "minitest/autorun"
require_relative "github_app"
require_relative "ci"

class HarnessCITest < Minitest::Test
  def check(name, conclusion, status: "completed") = { "name" => name, "status" => status, "conclusion" => conclusion, "html_url" => "u" }

  def read(checks: [], statuses: [], suites: [])
    HarnessCI.read(->(path) { { "check_runs" => checks, "statuses" => statuses, "check_suites" => suites } })
  end

  def test_passes_only_when_something_ran_and_nothing_is_wrong
    assert_equal "passed", read(checks: [check("test", "success"), check("docs", "skipped")]).first
    assert_equal "none", read.first
    assert_equal "none", read(checks: [check("test", "skipped")]).first
    assert_equal "inconclusive", read(checks: [check("test", "success"), check("lint", "cancelled")]).first
    assert_equal "inconclusive", read(checks: [check("test", "something new")]).first
  end

  def test_one_failure_is_a_failure_even_while_others_run
    state, checks = read(checks: [check("test", "failure"), check("lint", nil, status: "in_progress")])
    assert_equal "failed", state
    assert_equal [%w[lint running], %w[test failure]], checks.map { |c| c.values_at("name", "result") }
  end

  def test_reads_commit_statuses_too
    status = ->(state) { [{ "context" => "ci/old", "state" => state, "target_url" => "u" }] }
    assert_equal %w[passed failed failed running], %w[success failure error pending].map { |s| read(statuses: status.(s)).first }
  end

  def test_waits_for_jobs_that_are_not_listed_yet
    open = { "status" => "in_progress", "latest_check_runs_count" => 1 }
    idle = { "status" => "queued", "latest_check_runs_count" => 0 }
    assert_equal "running", read(checks: [check("build", "success")], suites: [open]).first
    assert_equal "passed", read(checks: [check("build", "success")], suites: [idle]).first
  end

  def test_says_when_the_app_may_not_look
    [403, 422].each do |status|
      app = Object.new
      app.define_singleton_method(:token_for) { |**| raise GithubApp::Error.new("no", status) }
      assert_raises(HarnessCI::NotAllowed) { HarnessCI.reader(app, owner: "o", repo: "r") }
    end
    down = Object.new
    down.define_singleton_method(:token_for) { |**| raise GithubApp::Error.new("down", 502) }
    assert_raises(GithubApp::Error) { HarnessCI.reader(down, owner: "o", repo: "r") }
  end
end

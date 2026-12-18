# frozen_string_literal: true

#   ruby playbooks/gems/baseline_test.rb

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "baseline"

class BaselineTest < Minitest::Test
  AUDIT = "Name: websocket-driver\nVersion: 0.9.1\nTitle: one\n\nName: websocket-driver\nVersion: 0.9.1\nTitle: two\n\nVulnerabilities found!\n"

  # A run directory with the given gate results, audit output and planned gems.
  def verdict(results, audit: "", gems: [{ "name" => "websocket-driver", "advisories" => [{ "id" => "GHSA-x" }] }])
    Dir.mktmpdir do |run|
      FileUtils.mkdir_p("#{run}/gates-before")
      results.each { |name, result| File.write("#{run}/gates-before/#{name}.result", "#{result}\n") }
      File.write("#{run}/gates-before/audit.txt", audit)
      File.write("#{run}/plan.json", JSON.generate("gems" => gems))
      Baseline.verdict(run)
    end
  end

  def test_all_checks_passing_is_acceptable
    assert_equal [true, "every check passed"], verdict({ "rspec" => "pass", "audit" => "pass" })
  end

  def test_a_failing_test_suite_is_never_acceptable
    ok, why = verdict({ "rspec" => "fail", "audit" => "fail" }, audit: AUDIT)
    refute ok
    assert_match(/audit, rspec/, why)
  end

  def test_advisories_only_against_the_planned_gem_are_acceptable
    ok, why = verdict({ "rspec" => "pass", "audit" => "fail" }, audit: AUDIT)
    assert ok
    assert_match(/websocket-driver, which this plan fixes/, why)
  end

  def test_an_advisory_against_another_gem_is_not_acceptable
    ok, why = verdict({ "rspec" => "pass", "audit" => "fail" }, audit: "#{AUDIT}Name: rack\nVersion: 3.0\n")
    refute ok
    assert_match(/doesn't fix: rack/, why)
  end

  def test_a_planned_gem_the_detector_found_no_advisory_for_does_not_count
    ok, = verdict({ "rspec" => "pass", "audit" => "fail" }, audit: AUDIT, gems: [{ "name" => "websocket-driver", "advisories" => [] }])
    refute ok
  end

  def test_an_audit_failure_that_names_no_gem_is_not_acceptable
    ok, = verdict({ "rspec" => "pass", "audit" => "fail" }, audit: "could not read the advisory database\n")
    refute ok
  end
end

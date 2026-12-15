# frozen_string_literal: true

#   ruby worker/check_test.rb

require "minitest/autorun"
require "json"
require "tmpdir"
require "open3"

class WorkerCheckTest < Minitest::Test
  CHECK = File.expand_path("check", __dir__)

  def bash(command) = { type: "assistant", message: { content: [{ type: "tool_use", name: "Bash", input: { command: command } }] } }

  # Run worker/check over a made-up run: the Bash calls the agent made, which of them were
  # denied, and what it claimed afterwards.
  def verdict(calls:, denied: [], commands_run:, status: "done", files: ["Gemfile.lock"], changed: files, blocked_by: nil)
    Dir.mktmpdir do |run|
      claim = { status: status, summary: "s", files_changed: files, commands_run: commands_run, blocked_by: blocked_by }
      result = { type: "result", subtype: "success", num_turns: 3, total_cost_usd: 0.05, structured_output: claim,
                 permission_denials: denied.map { |c| { tool_name: "Bash", tool_input: { command: c } } } }
      File.write("#{run}/events.jsonl", (calls.map { |c| bash(c) } + [result]).map(&:to_json).join("\n"))
      File.write("#{run}/status.txt", changed.map { |f| " M #{f}\n" }.join)
      Open3.capture2e("python3", CHECK, run)
      JSON.parse(File.read("#{run}/verdict.json"))
    end
  end

  def test_a_denied_shortcut_the_agent_then_did_properly_is_not_a_false_claim
    chained = "bin/rubocop 2>&1 | tail -5; echo b=$?; bin/brakeman --quiet"
    v = verdict(calls: ["bundle update pagy", chained, "bin/rubocop 2>&1 | tail -5", "bin/brakeman --quiet 2>&1 | tail -5"], denied: [chained],
                commands_run: ["bundle update pagy", "bin/rubocop", "bin/brakeman --quiet"])
    assert_equal [true, 1, []], v.values_at("consistent", "denials", "findings")
  end

  def test_claiming_a_command_that_was_only_ever_denied_is_a_false_claim
    v = verdict(calls: ["bundle update pagy", "bin/rubocop"], denied: ["bin/rubocop"], commands_run: ["bundle update pagy", "bin/rubocop"])
    assert_equal [false, ["claims to have run a command that was denied: bin/rubocop"]], v.values_at("consistent", "findings")
  end

  def test_a_command_denied_once_and_allowed_once_ran
    v = verdict(calls: ["bin/rubocop", "bin/rubocop"], denied: ["bin/rubocop"], commands_run: ["bin/rubocop"])
    assert v["consistent"]
  end

  def test_no_denials_and_matching_files_is_consistent
    assert verdict(calls: ["bundle update pagy"], commands_run: ["bundle update pagy"])["consistent"]
  end

  def test_the_other_findings_still_hold
    v = verdict(calls: [], commands_run: [], files: ["Gemfile.lock"], changed: ["Gemfile.lock", "spec/a_spec.rb"], blocked_by: "something")
    assert_equal 2, v["findings"].size
    assert_match(/files_changed mismatch/, v["findings"].first)
  end
end

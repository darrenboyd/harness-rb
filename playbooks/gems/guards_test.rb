# frozen_string_literal: true

# A guard that has never been seen to fail isn't known to work. Each test here hands the guards a
# change that should be refused and checks that it is.
#
#   ruby playbooks/gems/guards_test.rb

require "minitest/autorun"
require_relative "guards"

class GuardsTest < Minitest::Test
  PLAN = { "tier" => 1, "gems" => [{ "name" => "puma", "installed" => "8.1.2", "target" => "8.1.3", "tier" => 1, "distance" => "patch" }] }.freeze

  # A lockfile in which puma depends on nio4r, and rack belongs to something else.
  LOCK = <<~LOCK
    GEM
      remote: https://rubygems.org/
      specs:
        nio4r (2.8.0)
        puma (8.1.3)
          nio4r (~> 2.0)
        rack (3.2.9)

    PLATFORMS
      ruby

    DEPENDENCIES
      puma
      rack

    BUNDLED WITH
       2.7.2
  LOCK

  def lock_diff(*lines) = "diff --git a/Gemfile.lock b/Gemfile.lock\n--- a/Gemfile.lock\n+++ b/Gemfile.lock\n@@ -1,3 +1,3 @@\n#{lines.join("\n")}\n"
  def file_diff(path) = "diff --git a/#{path} b/#{path}\n--- a/#{path}\n+++ b/#{path}\n@@ -1 +1 @@\n-old\n+new\n"
  PUMA = ["-    puma (8.1.2)", "+    puma (8.1.3)"].freeze

  def check(diff, mode: :attempt) = Guards.check(diff: diff, plan: PLAN, lock_after: LOCK, mode: mode)
  def failed(verdict) = verdict[:guards].reject { |g| g[:passed] }.map { |g| g[:guard] }

  def test_a_plain_bump_passes
    verdict = check(lock_diff(*PUMA))
    assert verdict[:passed], failed(verdict).inspect
    assert_equal [["puma", "planned"]], verdict[:moves].map { |m| [m[:name], m[:why]] }
  end

  def test_a_gem_the_planned_one_requires_is_forced_and_allowed
    verdict = check(lock_diff(*PUMA, "-    nio4r (2.7.4)", "+    nio4r (2.8.0)"))
    assert verdict[:passed], failed(verdict).inspect
    assert_equal "forced", verdict[:moves].find { |m| m[:name] == "nio4r" }[:why]
  end

  # A gem with compiled code is locked once for each platform, with the platform after the version.
  def test_a_gem_locked_per_platform_passes_and_is_still_held_to_its_target
    plan = { "tier" => 1, "gems" => [{ "name" => "pg", "installed" => "1.7.0", "target" => "1.7.1", "tier" => 1, "distance" => "patch" }] }
    lock = LOCK.sub("    rack (3.2.9)", "    pg (1.7.1-aarch64-linux)\n    pg (1.7.1-x86_64-linux)\n    rack (3.2.9)")
    lines = ->(to) { ["-    pg (1.7.0-aarch64-linux)", "-    pg (1.7.0-x86_64-linux)", "+    pg (#{to}-aarch64-linux)", "+    pg (#{to}-x86_64-linux)",
                      "-  pg (1.7.0-x86_64-linux) sha256=d0a24f", "+  pg (#{to}-x86_64-linux) sha256=38fb45"] }

    verdict = Guards.check(diff: lock_diff(*lines.("1.7.1")), plan: plan, lock_after: lock, mode: :attempt)
    assert_empty failed(verdict)
    assert_equal [{ name: "pg", from: "1.7.0", to: "1.7.1", why: "planned", distance: "patch" }], verdict[:moves]

    too_far = Guards.check(diff: lock_diff(*lines.("1.8.0")), plan: plan, lock_after: lock, mode: :attempt)
    assert_includes failed(too_far), "every planned gem moved forward, and no further than its target"
  end

  def test_an_unrelated_gem_moving_is_refused
    verdict = check(lock_diff(*PUMA, "-    rack (3.2.8)", "+    rack (3.2.9)"))
    assert_includes failed(verdict), "every other gem that moved is tied to a planned one"
  end

  def test_a_forced_major_raises_the_tier
    verdict = check(lock_diff(*PUMA, "-    nio4r (1.9.0)", "+    nio4r (2.8.0)"))
    assert verdict[:passed]
    assert_equal 2, verdict[:tier]
  end

  def test_going_past_the_target_is_refused
    verdict = check(lock_diff("-    puma (8.1.2)", "+    puma (8.1.4)"))
    assert_includes failed(verdict), "every planned gem moved forward, and no further than its target"
  end

  def test_stopping_short_of_the_target_is_allowed
    plan = { "tier" => 1, "gems" => [{ "name" => "puma", "installed" => "8.1.2", "target" => "8.2.0", "tier" => 1, "distance" => "minor" }] }
    assert Guards.check(diff: lock_diff(*PUMA), plan: plan, lock_after: LOCK)[:passed]
  end

  def test_a_gem_that_depends_on_the_planned_one_may_move_and_raises_the_tier
    plan = { "tier" => 1, "gems" => [{ "name" => "nio4r", "installed" => "2.7.4", "target" => "2.8.0", "tier" => 1, "distance" => "minor" }] }
    verdict = Guards.check(diff: lock_diff("-    nio4r (2.7.4)", "+    nio4r (2.8.0)", *PUMA), plan: plan, lock_after: LOCK)
    assert verdict[:passed], failed(verdict).inspect
    assert_equal "dependent", verdict[:moves].find { |m| m[:name] == "puma" }[:why]
    assert_equal 2, verdict[:tier]
  end

  def test_lifting_a_hold_may_edit_only_that_gems_line
    gemfile = ->(line) { %(diff --git a/Gemfile b/Gemfile\n--- a/Gemfile\n+++ b/Gemfile\n@@ -1 +1 @@\n-gem "puma", "< 8.1.3"\n+#{line}\n) }
    ok = Guards.check(diff: gemfile.(%(gem "puma")) + lock_diff(*PUMA), plan: PLAN, lock_after: LOCK, mode: :hold)
    assert ok[:passed], failed(ok).inspect
    bad = Guards.check(diff: gemfile.(%(gem "evil")) + lock_diff(*PUMA), plan: PLAN, lock_after: LOCK, mode: :hold)
    assert_includes failed(bad), "the Gemfile changed only the planned gems' lines"
    assert_includes failed(Guards.check(diff: gemfile.(%(gem "puma")) + lock_diff(*PUMA), plan: PLAN, lock_after: LOCK)), "only allowed files changed"
  end

  def test_a_downgrade_is_refused
    verdict = check(lock_diff(*PUMA, "-    nio4r (2.8.0)", "+    nio4r (2.7.0)"))
    assert_includes failed(verdict), "no gem went backwards"
  end

  def test_a_changed_gem_source_is_refused
    verdict = check(lock_diff(*PUMA, "-  remote: https://rubygems.org/", "+  remote: https://gems.example.com/"))
    assert_includes failed(verdict), "the lockfile changed only gem versions"
  end

  def test_a_changed_spec_is_refused_even_for_an_agent
    verdict = check(lock_diff(*PUMA) + file_diff("spec/models/song_spec.rb"), mode: :agent)
    assert_includes failed(verdict), "no spec, CI or tooling file changed"
  end

  def test_a_changed_workflow_is_refused
    verdict = check(lock_diff(*PUMA) + file_diff(".github/workflows/ci.yml"), mode: :agent)
    assert_includes failed(verdict), "no spec, CI or tooling file changed"
  end

  def test_refuses_a_change_to_the_projects_own_settings_file
    verdict = check(lock_diff(*PUMA) + file_diff(".harness.yml"), mode: :agent)

    assert_includes failed(verdict), "no spec, CI or tooling file changed"
  end

  def test_app_code_is_refused_without_a_model_and_allowed_for_an_agent
    diff = lock_diff(*PUMA) + file_diff("app/models/song.rb")
    assert_includes failed(check(diff)), "only allowed files changed"
    assert check(diff, mode: :agent)[:passed]
  end

  def test_an_agent_changing_app_code_raises_the_tier
    assert_equal 2, check(lock_diff(*PUMA) + file_diff("config/initializers/x.rb"), mode: :agent)[:tier]
    assert_equal 1, check(lock_diff(*PUMA), mode: :agent)[:tier]
  end

  # The size of a step is read from the lockfile, whatever the worker said it was.

  def plan_for(distance, tier: 1, **more) = { "tier" => tier, "gems" => [{ "name" => "puma", "installed" => "8.1.2", "target" => "9.0.0", "tier" => tier, "distance" => distance }], **more }
  STEP = "no gem at a low tier took a bigger step than the plan named"

  def test_a_step_bigger_than_the_plan_named_is_refused_at_a_low_tier
    { ["patch", "8.2.0"] => /puma 8.1.2 -> 8.2.0 is minor, planned as "patch"/, ["patch", "9.0.0"] => /is major, planned as "patch"/, ["minor", "9.0.0"] => /is major, planned as "minor"/ }.each do |(said, to), why|
      verdict = Guards.check(diff: lock_diff("-    puma (8.1.2)", "+    puma (#{to})"), plan: plan_for(said), lock_after: LOCK)

      assert_includes failed(verdict), STEP, "#{said} to #{to}"
      assert_match why, verdict[:guards].find { |g| g[:guard] == STEP }[:detail]
    end
  end

  def test_a_step_no_bigger_than_the_plan_named_passes
    [["patch", "8.1.3"], ["minor", "8.1.3"], ["minor", "8.2.0"]].each do |said, to|
      refute_includes failed(Guards.check(diff: lock_diff("-    puma (8.1.2)", "+    puma (#{to})"), plan: plan_for(said), lock_after: LOCK)), STEP, "#{said} to #{to}"
    end
  end

  def test_a_low_tier_with_no_known_step_is_refused
    [nil, "tiny", "major"].each do |said|
      expected = said == "major" ? [] : [STEP] # a major at a low tier can't happen, and a major step within "major" is within it
      assert_equal expected, failed(Guards.check(diff: lock_diff("-    puma (8.1.2)", "+    puma (9.0.0)"), plan: plan_for(said), lock_after: LOCK)) & [STEP], said.inspect
    end
  end

  def test_a_flagged_gem_may_take_any_step
    refute_includes failed(Guards.check(diff: lock_diff("-    puma (8.1.2)", "+    puma (9.0.0)"), plan: plan_for("patch", tier: 2), lock_after: LOCK)), STEP
  end

  def test_a_batch_with_a_gem_above_tier_one_is_refused
    batch = "a batch holds only routine gems"

    assert_includes failed(Guards.check(diff: lock_diff(*PUMA), plan: plan_for("patch", tier: 2, "batch" => true), lock_after: LOCK)), batch
    assert_includes failed(Guards.check(diff: lock_diff(*PUMA), plan: plan_for("patch", "batch" => true).tap { it["gems"].first.delete("tier") }, lock_after: LOCK)), batch
    refute_includes failed(Guards.check(diff: lock_diff(*PUMA), plan: plan_for("patch", "batch" => true), lock_after: LOCK)), batch
    refute_includes failed(Guards.check(diff: lock_diff(*PUMA), plan: plan_for("patch", tier: 2), lock_after: LOCK)), batch
  end
end

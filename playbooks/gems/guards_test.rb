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

  # The change as the gate's own git would report it (gate/read_change.rb): these tests write the
  # diff by hand, so the list of files is taken from the headers they wrote.
  def change(diff, lock_after = LOCK, modes: {})
    paths = diff.scan(%r{^diff --git a/(.+) b/(.+)$}).flatten.uniq
    { "applies" => true, "files" => paths.map { |path| { "path" => path, "status" => "M", "mode" => modes.fetch(path, "100644") } }, "diff" => diff, "lock_after" => lock_after }
  end

  def guards(sensitive: [], **) = Guards.check(sensitive: sensitive, **)
  def check(diff, mode: :attempt) = guards(change: change(diff, LOCK), plan: PLAN, mode: mode)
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

    verdict = guards(change: change(lock_diff(*lines.("1.7.1")), lock), plan: plan, mode: :attempt)
    assert_empty failed(verdict)
    assert_equal [{ name: "pg", from: "1.7.0", to: "1.7.1", why: "planned", distance: "patch" }], verdict[:moves]

    too_far = guards(change: change(lock_diff(*lines.("1.8.0")), lock), plan: plan, mode: :attempt)
    assert_includes failed(too_far), "every planned gem moved forward, and no further than its target"
  end

  def test_an_unrelated_gem_moving_is_refused
    verdict = check(lock_diff(*PUMA, "-    rack (3.2.8)", "+    rack (3.2.9)"))
    assert_includes failed(verdict), "every other gem that moved is tied to a planned one"
  end

  def test_a_required_gem_that_moves_by_more_than_a_patch_raises_the_tier
    { "1.9.0" => "major", "2.7.4" => "minor" }.each do |from, step|
      verdict = check(lock_diff(*PUMA, "-    nio4r (#{from})", "+    nio4r (2.8.0)"))

      assert verdict[:passed], step
      assert_equal 2, verdict[:tier], step
      assert_equal ["a required gem moved by more than a patch (nio4r #{from} -> 2.8.0)"], verdict[:tier_raised_because]
    end
  end

  def test_a_required_gem_that_moves_by_a_patch_or_is_new_leaves_the_tier_alone
    patch = check(lock_diff(*PUMA, "-    nio4r (2.8.0)", "+    nio4r (2.8.1)"))
    added = check(lock_diff(*PUMA, "+    nio4r (2.8.0)"))

    [patch, added].each do |verdict|
      assert_equal 1, verdict[:tier]
      assert_empty verdict[:tier_raised_because]
    end
  end

  def test_a_planned_gems_own_minor_step_is_not_what_raises_it
    plan = { "tier" => 1, "gems" => [{ "name" => "puma", "installed" => "8.1.2", "target" => "8.2.0", "tier" => 1, "distance" => "minor" }] }
    verdict = guards(change: change(lock_diff("-    puma (8.1.2)", "+    puma (8.2.0)")), plan: plan)

    assert_equal [1, []], verdict.values_at(:tier, :tier_raised_because)
  end

  def test_going_past_the_target_is_refused
    verdict = check(lock_diff("-    puma (8.1.2)", "+    puma (8.1.4)"))
    assert_includes failed(verdict), "every planned gem moved forward, and no further than its target"
  end

  def test_stopping_short_of_the_target_is_allowed
    plan = { "tier" => 1, "gems" => [{ "name" => "puma", "installed" => "8.1.2", "target" => "8.2.0", "tier" => 1, "distance" => "minor" }] }
    assert guards(change: change(lock_diff(*PUMA), LOCK), plan: plan)[:passed]
  end

  def test_a_gem_that_depends_on_the_planned_one_may_move_and_raises_the_tier
    plan = { "tier" => 1, "gems" => [{ "name" => "nio4r", "installed" => "2.7.4", "target" => "2.8.0", "tier" => 1, "distance" => "minor" }] }
    verdict = guards(change: change(lock_diff("-    nio4r (2.7.4)", "+    nio4r (2.8.0)", *PUMA), LOCK), plan: plan)
    assert verdict[:passed], failed(verdict).inspect
    assert_equal "dependent", verdict[:moves].find { |m| m[:name] == "puma" }[:why]
    assert_equal 2, verdict[:tier]
  end

  def test_lifting_a_hold_may_edit_only_that_gems_line
    gemfile = ->(line) { %(diff --git a/Gemfile b/Gemfile\n--- a/Gemfile\n+++ b/Gemfile\n@@ -1 +1 @@\n-gem "puma", "< 8.1.3"\n+#{line}\n) }
    ok = guards(change: change(gemfile.(%(gem "puma")) + lock_diff(*PUMA), LOCK), plan: PLAN, mode: :hold)
    assert ok[:passed], failed(ok).inspect
    bad = guards(change: change(gemfile.(%(gem "evil")) + lock_diff(*PUMA), LOCK), plan: PLAN, mode: :hold)
    assert_includes failed(bad), "the Gemfile changed only the planned gems' lines"
    assert_includes failed(guards(change: change(gemfile.(%(gem "puma")) + lock_diff(*PUMA), LOCK), plan: PLAN)), "only allowed files changed"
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
      verdict = guards(change: change(lock_diff("-    puma (8.1.2)", "+    puma (#{to})"), LOCK), plan: plan_for(said))

      assert_includes failed(verdict), STEP, "#{said} to #{to}"
      assert_match why, verdict[:guards].find { |g| g[:guard] == STEP }[:detail]
    end
  end

  def test_a_step_no_bigger_than_the_plan_named_passes
    [["patch", "8.1.3"], ["minor", "8.1.3"], ["minor", "8.2.0"]].each do |said, to|
      refute_includes failed(guards(change: change(lock_diff("-    puma (8.1.2)", "+    puma (#{to})"), LOCK), plan: plan_for(said))), STEP, "#{said} to #{to}"
    end
  end

  def test_a_low_tier_with_no_known_step_is_refused
    [nil, "tiny", "major"].each do |said|
      expected = said == "major" ? [] : [STEP] # a major at a low tier can't happen, and a major step within "major" is within it
      assert_equal expected, failed(guards(change: change(lock_diff("-    puma (8.1.2)", "+    puma (9.0.0)"), LOCK), plan: plan_for(said))) & [STEP], said.inspect
    end
  end

  def test_a_flagged_gem_may_take_any_step
    refute_includes failed(guards(change: change(lock_diff("-    puma (8.1.2)", "+    puma (9.0.0)"), LOCK), plan: plan_for("patch", tier: 2))), STEP
  end

  def test_a_batch_with_a_gem_above_tier_one_is_refused
    batch = "a batch holds only routine gems"

    assert_includes failed(guards(change: change(lock_diff(*PUMA), LOCK), plan: plan_for("patch", tier: 2, "batch" => true))), batch
    assert_includes failed(guards(change: change(lock_diff(*PUMA), LOCK), plan: plan_for("patch", "batch" => true).tap { it["gems"].first.delete("tier") })), batch
    refute_includes failed(guards(change: change(lock_diff(*PUMA), LOCK), plan: plan_for("patch", "batch" => true))), batch
    refute_includes failed(guards(change: change(lock_diff(*PUMA), LOCK), plan: plan_for("patch", tier: 2))), batch
  end

  # What the guards are told changed comes from the gate's own git, not from the diff's text.

  def test_a_file_the_diff_text_does_not_show_is_still_judged
    hidden = change(lock_diff(*PUMA)).tap { it["files"] << { "path" => "config/initializers/zz audit.rb", "status" => "A", "mode" => "100644" } }
    assert_equal ["only allowed files changed"], failed(guards(change: hidden, plan: PLAN))

    tooling = change(lock_diff(*PUMA)).tap { it["files"] << { "path" => "bin/rails x", "status" => "A", "mode" => "100755" } }
    assert_equal ["only allowed files changed", "no spec, CI or tooling file changed"], failed(guards(change: tooling, plan: PLAN, mode: :agent)) & ["only allowed files changed", "no spec, CI or tooling file changed"]
  end

  def test_a_diff_that_does_not_apply_or_was_never_read_is_refused
    unread = guards(change: { "applies" => false, "error" => "patch does not apply" }, plan: PLAN)

    refute unread[:passed]
    assert_includes failed(unread), "the diff applies to a clean copy of main"
    assert_equal "patch does not apply", unread[:guards].first[:detail]
    refute guards(change: change(lock_diff(*PUMA)).merge("applies" => nil), plan: PLAN)[:passed]
  end

  def test_a_link_or_a_submodule_is_refused
    %w[120000 160000].each do |mode|
      verdict = guards(change: change(lock_diff(*PUMA) + file_diff("app/models/user.rb"), modes: { "app/models/user.rb" => mode }), plan: PLAN, mode: :agent)
      assert_equal ["no file is a link or a submodule"], failed(verdict), mode
    end
    assert guards(change: change(lock_diff(*PUMA) + file_diff("app/models/user.rb"), modes: { "app/models/user.rb" => "100755" }), plan: PLAN, mode: :agent)[:passed]
  end

  def test_one_platform_of_a_gem_going_further_than_the_rest_is_refused
    plan = { "tier" => 1, "gems" => [{ "name" => "pg", "installed" => "1.7.0", "target" => "1.7.1", "tier" => 1, "distance" => "patch" }] }
    lines = ["-    pg (1.7.0-aarch64-linux)", "-    pg (1.7.0-x86_64-linux)", "+    pg (2.0.0-aarch64-linux)", "+    pg (1.7.1-x86_64-linux)"]
    verdict = guards(change: change(lock_diff(*lines), nil), plan: plan)

    assert_equal ["every planned gem moved forward, and no further than its target", "every gem is locked at one version, on every platform", "no gem at a low tier took a bigger step than the plan named"], failed(verdict)
    assert_equal "2.0.0", verdict[:moves].first[:to]
    # The order of the lines makes no difference.
    assert_equal failed(verdict), failed(guards(change: change(lock_diff(*lines.reverse), nil), plan: plan))
  end

  STRAY = "only gems that moved have other lines changed"

  def test_a_requirement_or_a_checksum_changed_for_a_gem_that_did_not_move_is_refused
    under_rack = lock_diff(*PUMA, "     rack (3.2.9)", "+      evil (>= 0)")
    checksum = lock_diff(*PUMA, "-  rack (3.2.9) sha256=#{"a" * 64}", "+  rack (3.2.9) sha256=#{"b" * 64}")
    dropped = lock_diff(*PUMA, "-  rack (3.2.9) sha256=#{"a" * 64}")
    nowhere = lock_diff("+      evil (>= 0)", *PUMA) # under no gem at all

    [under_rack, checksum, dropped, nowhere].each { |diff| assert_equal [STRAY], failed(check(diff)), diff }
    assert_equal "changed without moving: +      evil (>= 0)", check(under_rack)[:guards].find { it[:guard] == STRAY }[:detail]
  end

  def test_a_gem_that_moved_may_change_its_requirements_and_its_checksum
    moved = lock_diff(*PUMA, "-      nio4r (~> 2.0)", "+      nio4r (~> 2.7)", " PLATFORMS", "-  puma (8.1.2) sha256=#{"a" * 64}", "+  puma (8.1.3) sha256=#{"b" * 64}")
    assert check(moved)[:passed], failed(check(moved)).inspect

    # The requirement lines stop belonging to puma at the next gem, and at the next section.
    next_gem = lock_diff(*PUMA, "       nio4r (~> 2.0)", "     rack (3.2.9)", "+      evil (>= 0)")
    next_section = lock_diff(*PUMA, " PLATFORMS", "+      evil (>= 0)")
    assert_equal [STRAY], failed(check(next_gem))
    assert_includes failed(check(next_section)), STRAY
  end

  # Rails and the project's sensitive gems are only ever reported. No plan names one, but a
  # planned gem's new version can require one to move.

  ONLY_REPORTED = "no gem that is only reported moved"
  # puma's new version requires activesupport and stripe; rack is required by nothing planned.
  REQUIRING = LOCK.sub("      nio4r (~> 2.0)\n", "      nio4r (~> 2.0)\n      activesupport (>= 8.1.1)\n      stripe (>= 12.6)\n")
                  .sub("    nio4r (2.8.0)\n", "    activesupport (8.1.1)\n    nio4r (2.8.0)\n").sub("    rack (3.2.9)\n", "    rack (3.2.9)\n    stripe (12.6.0)\n")
  RAILS_PART = ["-    activesupport (8.1.0)", "+    activesupport (8.1.1)"].freeze
  STRIPE = ["-    stripe (12.0.0)", "+    stripe (12.6.0)"].freeze

  def test_a_part_of_rails_a_planned_gem_requires_is_refused_however_small_the_step
    verdict = guards(change: change(lock_diff(*PUMA, *RAILS_PART), REQUIRING), plan: PLAN)

    assert_equal [ONLY_REPORTED], failed(verdict)
    assert_equal "forced", verdict[:moves].find { it[:name] == "activesupport" }[:why]
    assert_equal "activesupport 8.1.0 -> 8.1.1", verdict[:guards].find { it[:guard] == ONLY_REPORTED }[:detail]
  end

  def test_a_gem_on_the_projects_sensitive_list_is_refused_and_the_same_gem_off_it_passes
    change = change(lock_diff(*PUMA, *STRIPE), REQUIRING)

    assert_equal [ONLY_REPORTED], failed(guards(change: change, plan: PLAN, sensitive: %w[stripe]))
    assert guards(change: change, plan: PLAN, sensitive: %w[pg])[:passed]
    assert guards(change: change, plan: PLAN)[:passed]
  end

  def test_it_is_refused_in_a_batch_and_when_it_depends_on_the_planned_gem
    batch = plan_for("patch", "batch" => true).tap { it["gems"].first["target"] = "8.1.3" }
    assert_equal [ONLY_REPORTED], failed(guards(change: change(lock_diff(*PUMA, *STRIPE), REQUIRING), plan: batch, sensitive: %w[stripe]))

    # nio4r is planned, and puma, which depends on it, had to move: puma is on the sensitive list.
    plan = { "tier" => 2, "gems" => [{ "name" => "nio4r", "installed" => "2.7.4", "target" => "2.8.0", "tier" => 2, "distance" => "minor" }] }
    dependent = guards(change: change(lock_diff("-    nio4r (2.7.4)", "+    nio4r (2.8.0)", *PUMA)), plan: plan, sensitive: %w[puma])
    assert_equal "dependent", dependent[:moves].find { it[:name] == "puma" }[:why]
    assert_equal [ONLY_REPORTED], failed(dependent)
  end

  def test_nothing_passes_when_the_sensitive_list_was_not_read
    verdict = Guards.check(change: change(lock_diff(*PUMA)), plan: PLAN, sensitive: nil)

    assert_equal [ONLY_REPORTED], failed(verdict)
    assert_equal "the project's sensitive list was not read", verdict[:guards].find { it[:guard] == ONLY_REPORTED }[:detail]
  end
end

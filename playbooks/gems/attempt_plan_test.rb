# frozen_string_literal: true

#   ruby playbooks/gems/attempt_plan_test.rb

require "minitest/autorun"
require "json"
require "open3"
require "tempfile"

class AttemptPlanTest < Minitest::Test
  def candidate(name, tier:, routine:, target: "1.0.1")
    { "key" => "shop:gem:#{name}:#{target}", "name" => name, "installed" => "1.0.0", "target" => target, "distance" => "patch", "groups" => %w[default],
      "tier" => tier, "tier_reasons" => ["tier #{tier} for a test"], "routine" => routine, "advisories" => [], "cooldown_bypass" => false }
  end

  CANDIDATES = lambda do |test|
    [test.candidate("uri", tier: 1, routine: true), test.candidate("rubocop", tier: 0, routine: true), test.candidate("puma", tier: 2, routine: false),
     test.candidate("pg", tier: 1, routine: false), # on the project's alone list
     test.candidate("rails", tier: 3, routine: false), test.candidate("json", tier: nil, routine: false, target: nil),
     test.candidate("old", tier: 1, routine: nil),  # a detection file from before gems were marked routine
     test.candidate("nokogiri", tier: 2, routine: false).merge("cooldown_bypass" => true, "target_age_days" => 4),
     test.candidate("rack", tier: 2, routine: false).merge("cooldown_bypass" => true, "target_age_days" => 2),
     test.candidate("crass", tier: 2, routine: false).merge("cooldown_bypass" => true), # its age isn't known
     test.candidate("loofah", tier: 2, routine: false).merge("cooldown_bypass" => true, "target_age_days" => -1)]
  end

  # [the plan, or nil when refused; what it said; whether it succeeded]
  def plan(*args)
    Tempfile.create(["detection", ".json"]) do |file|
      file.write(JSON.generate("app" => "shop", "detected_at" => "2026-12-28T10:00:00Z", "candidates" => CANDIDATES.(self)))
      file.flush
      out, err, status = Open3.capture3("ruby", File.join(__dir__, "attempt_plan.rb"), file.path, *args)
      [status.success? ? JSON.parse(out) : nil, err, status.success?]
    end
  end

  def test_a_batch_of_routine_gems_is_planned_and_says_it_is_a_batch
    made, = plan("--batch", "uri", "rubocop")

    assert_equal [true, %w[uri rubocop], 1], [made["batch"], made["gems"].map { it["name"] }, made["tier"]]
  end

  def test_a_plan_that_is_not_a_batch_says_so
    made, = plan("uri", "puma")

    assert_equal [false, 2], [made["batch"], made["tier"]]
  end

  def test_one_gem_that_is_not_routine_refuses_the_whole_batch
    { "puma" => /puma is not routine \(tier 2/, "pg" => /pg is not routine/, "old" => /old is not routine/ }.each do |name, why|
      made, err, ok = plan("--batch", "uri", name)

      refute ok, name
      assert_nil made
      assert_match why, err
    end
  end

  def test_a_batch_still_refuses_what_any_plan_refuses
    assert_match(/rails is tier 3/, plan("--batch", "rails")[1])
    assert_match(/json has no target/, plan("--batch", "json")[1])
    assert_match(/sinatra is not a candidate/, plan("--batch", "uri", "sinatra")[1])
    assert_match(/usage/, plan("--batch")[1])
  end

  def test_a_batch_never_lifts_a_hold
    made, err, ok = plan("--batch", "--lift-hold", "uri")

    assert_equal [false, nil], [ok, made]
    assert_match(/a batch never lifts a hold/, err)
  end

  # A fix allowed inside the cooldown shortens it only as far as its target's age.

  def test_a_fix_inside_the_cooldown_shortens_it_to_the_age_of_its_target
    assert_equal [true, 4], plan("nokogiri").first.values_at("cooldown_bypass", "cooldown")
  end

  def test_several_fixes_together_shorten_it_to_the_youngest_target
    assert_equal 2, plan("nokogiri", "rack").first["cooldown"]
    assert_equal 2, plan("nokogiri", "rack", "uri").first["cooldown"] # a gem that needs no bypass doesn't count
  end

  def test_an_age_that_is_not_known_switches_the_cooldown_off_and_leaves_it_to_the_gate
    assert_equal 0, plan("crass").first["cooldown"]
    assert_equal 0, plan("nokogiri", "crass").first["cooldown"]
    assert_equal 0, plan("loofah").first["cooldown"]
  end

  def test_a_plan_that_needs_no_bypass_leaves_the_projects_cooldown_alone
    assert_equal [false, nil], plan("uri", "puma").first.values_at("cooldown_bypass", "cooldown")
  end
end

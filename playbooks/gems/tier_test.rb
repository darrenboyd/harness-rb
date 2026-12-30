# frozen_string_literal: true

#   ruby playbooks/gems/tier_test.rb
#
# One test for each row of the table in README.md, and one for each past update that went wrong.

require "minitest/autorun"
require_relative "tier"

class TierTest < Minitest::Test
  RUNTIME = %w[default].freeze
  DEV = %w[development test].freeze

  def candidate(name, distance, groups: RUNTIME, target: "1.0.1", advisories: [], **more)
    { "name" => name, "distance" => distance, "groups" => groups, "target" => target, "advisories" => advisories }.merge(more.transform_keys(&:to_s))
  end

  # The tier, and whether the candidate would go in the batch.
  def sorted(candidate, sensitive: [], alone: [])
    tier, = Tier.for(candidate, sensitive: sensitive)
    [tier, Tier.routine?(candidate.merge("tier" => tier), alone: alone)]
  end

  def test_a_patch_is_routine_wherever_the_gem_is_loaded
    assert_equal [0, true], sorted(candidate("rubocop", "patch", groups: DEV))
    assert_equal [1, true], sorted(candidate("puma", "patch"))
  end

  def test_a_minor_step_is_routine_only_in_a_development_or_test_gem
    assert_equal [1, true], sorted(candidate("factory_bot", "minor", groups: DEV))
    assert_equal [2, false], sorted(candidate("puma", "minor"))
    assert_equal [2, false], sorted(candidate("puma", "minor", groups: %w[development production]))
  end

  def test_a_major_step_is_never_routine
    assert_equal [2, false], sorted(candidate("rubocop", "major", groups: DEV))
    assert_equal [2, false], sorted(candidate("redis", "major"))
  end

  def test_a_fix_for_an_advisory_is_never_routine_however_small
    assert_equal [2, false], sorted(candidate("rack", "patch", advisories: [{ "id" => "GHSA-1" }]))
    assert_equal [2, false], sorted(candidate("rubocop", "patch", groups: DEV, advisories: [{ "id" => "GHSA-1" }]))
  end

  def test_rails_and_the_sensitive_list_are_reported_and_never_routine
    assert_equal [3, false], sorted(candidate("activerecord", "patch"))
    assert_equal [3, false], sorted(candidate("stripe", "patch"), sensitive: %w[stripe])
    assert_equal [3, false], sorted(candidate("stripe", "patch"), sensitive: %w[stripe], alone: %w[stripe])
  end

  def test_a_gem_that_cannot_move_has_no_tier_and_is_not_routine
    assert_equal [nil, false], sorted(candidate("puma", nil, target: nil, held_by: "the 7-day cooldown"))
  end

  def test_a_gem_on_the_alone_list_keeps_its_tier_and_stays_out_of_the_batch
    assert_equal [1, false], sorted(candidate("pg", "patch"), alone: %w[pg])
    assert_equal [1, true], sorted(candidate("pg", "patch"), alone: %w[pgvector])
  end

  def test_a_step_of_unknown_size_is_flagged_and_not_routine
    [nil, "", "tiny", "PATCH"].each do |distance|
      tier, reasons = Tier.for(candidate("puma", distance, groups: DEV))

      assert_equal 2, tier, distance.inspect
      assert_match(/unknown size/, reasons.first)
      refute Tier.routine?(candidate("puma", distance).merge("tier" => tier))
    end
  end

  def test_a_candidate_with_no_tier_is_not_routine
    refute Tier.routine?(candidate("puma", "patch"))
    refute Tier.routine?(candidate("puma", "patch").merge("tier" => nil))
  end

  def test_the_same_facts_always_give_the_same_answer
    facts = candidate("puma", "patch")

    assert_equal Tier.for(facts), Tier.for(facts.dup)
    assert_equal sorted(facts), sorted(facts)
  end

  # The updates that went wrong when they were done by hand. None may be routine.

  def test_json_2_to_3_which_was_pinned_back_the_same_day
    assert_equal [2, false], sorted(candidate("json", "major", installed: "2.21.1", target: "3.0.2"))
  end

  def test_the_minor_runtime_step_that_needed_a_stylesheet_changed
    assert_equal [2, false], sorted(candidate("tailwindcss-ruby", "minor", installed: "4.1.18", target: "4.2.0"))
  end

  def test_the_majors_that_needed_views_changed
    assert_equal [2, false], sorted(candidate("tailwindcss-rails", "major", installed: "3.3.1", target: "4.0.0"))
  end

  # Only "development" and "test" lower a tier. A group the rules haven't heard of may run in
  # production, and so may a gem that names no group.

  def test_a_gem_in_any_other_group_or_in_none_is_treated_as_runtime
    [%w[worker], %w[staging], %w[assets test], [], nil].each do |groups|
      tier, reasons = Tier.for(candidate("sidekiq", "minor", groups: groups))
      assert_equal [2, ["minor, runtime"]], [tier, reasons], groups.inspect
    end
  end

  def test_a_gem_in_development_or_test_only_still_takes_the_lower_tier
    [%w[development], %w[test], %w[development test]].each do |groups|
      assert_equal [1, ["minor, development or test only"]], Tier.for(candidate("rubocop", "minor", groups: groups)), groups.inspect
    end
    assert_equal [2, ["minor, runtime"]], Tier.for(candidate("puma", "minor", groups: %w[default]))
    assert_equal [2, ["minor, runtime"]], Tier.for(candidate("puma", "minor", groups: %w[production]))
  end
end

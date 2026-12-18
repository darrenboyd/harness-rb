# frozen_string_literal: true

#   ruby playbooks/gems/decide_test.rb

require "minitest/autorun"
require_relative "decide"

class DecideTest < Minitest::Test
  NOW = Time.parse("2026-12-06T12:00:00Z")

  def candidate(name, target = "1.0.1", tier: 1, advisories: [])
    { "name" => name, "key" => target && "shop:gem:#{name}:#{target}", "target" => target, "tier" => target && tier,
      "tier_reasons" => [target ? "patch, runtime" : "held by the 7-day cooldown"], "advisories" => advisories }
  end

  def pull(number, state, keys: [], moves: [], behind: 0, head: "abc", harness_head: "abc", **more)
    { number: number, state: state, keys: keys, moves: moves, behind: behind, head: head, harness_head: harness_head, **more }
  end

  def decide(candidates, pulls: [], ledger: {})
    Decide.call(candidates: candidates, pulls: pulls, ledger: ledger, now: NOW).to_h { |d| [d.names.join("+"), [d.action, d.reason]] }
  end

  def test_a_new_candidate_is_attempted
    assert_equal :attempt, decide([candidate("puma")])["puma"].first
  end

  def test_running_twice_does_not_propose_twice
    result = decide([candidate("puma")], pulls: [pull(30, "open", keys: ["shop:gem:puma:1.0.1"])])["puma"]
    assert_equal [:skip, "already proposed in #30"], result
  end

  def test_an_open_pull_request_behind_main_is_refreshed_first_and_outside_the_cap
    pulls = [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 2), pull(31, "open"), pull(32, "open")]
    result = decide([candidate("aaa", tier: 0), candidate("puma")], pulls: pulls)
    assert_equal [:refresh, "#30 is 2 commits behind main; doing it again on the new main"], result["puma"]
    assert_equal %w[puma aaa], result.keys
    assert_equal :wait, result["aaa"].first
  end

  def test_a_pull_request_for_several_gems_is_refreshed_as_one
    keys = ["shop:gem:rack:1.0.1", "shop:gem:puma:1.0.1"]
    decisions = Decide.call(candidates: [candidate("rack"), candidate("puma")], pulls: [pull(30, "open", keys: keys, behind: 1)], ledger: {}, now: NOW)
    assert_equal [[%w[rack puma], :refresh, 30]], decisions.map { |d| [d.names, d.action, d.pull] }
  end

  def test_a_branch_someone_else_changed_is_left_alone
    result = decide([candidate("puma")], pulls: [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 1, head: "def")])["puma"]
    assert_equal :skip, result.first
    assert_match(/changed by someone else/, result.last)
  end

  def test_a_refresh_that_failed_is_parked_not_retried
    ledger = { "shop:gem:puma:1.0.1" => [{ "outcome" => "refresh_failed", "at" => "2026-12-05T12:00:00Z", "run" => "a9" }] }
    assert_equal :parked, decide([candidate("puma")], pulls: [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 1)], ledger: ledger)["puma"].first
  end

  def test_a_pull_request_a_person_closed_is_not_reopened
    assert_equal :skip, decide([candidate("puma")], pulls: [pull(30, "closed", keys: ["shop:gem:puma:1.0.1"])])["puma"].first
  end

  def test_a_newer_version_of_a_closed_one_is_new_work
    assert_equal :attempt, decide([candidate("puma", "1.0.2")], pulls: [pull(30, "closed", keys: ["shop:gem:puma:1.0.1"])])["puma"].first
  end

  def test_a_gem_another_open_pull_request_already_moves_is_left_alone
    result = decide([candidate("semantic_logger")], pulls: [pull(31, "open", keys: ["shop:gem:rails_semantic_logger:5.3.0"], moves: %w[rails_semantic_logger semantic_logger])])
    assert_equal [:skip, "#31 already moves it"], result["semantic_logger"]
  end

  def test_a_gem_bundler_would_not_move_is_asked_about_again_only_after_a_week
    tried = ->(at) { { "shop:gem:marcel:1.0.1" => [{ "outcome" => "not_moved", "at" => at, "run" => "a1" }] } }
    assert_equal :held, decide([candidate("marcel")], ledger: tried.("2026-12-05T12:00:00Z"))["marcel"].first
    assert_equal :attempt, decide([candidate("marcel")], ledger: tried.("2026-11-28T12:00:00Z"))["marcel"].first
  end

  def test_an_upgrade_that_broke_is_parked_for_a_person
    ledger = { "shop:gem:phlex:1.0.1" => [{ "outcome" => "repair_failed", "at" => "2026-12-05T12:00:00Z", "run" => "r9" }] }
    assert_equal :parked, decide([candidate("phlex")], ledger: ledger)["phlex"].first
  end

  def test_a_run_that_died_is_tried_again_once_then_parked
    died = { "outcome" => "died", "at" => "2026-12-05T12:00:00Z", "run" => "a1" }
    assert_equal :attempt, decide([candidate("puma")], ledger: { "shop:gem:puma:1.0.1" => [died] })["puma"].first
    assert_equal :parked, decide([candidate("puma")], ledger: { "shop:gem:puma:1.0.1" => [died, died] })["puma"].first
  end

  def test_parked_work_a_person_asked_to_try_again_is_attempted_once_more
    broke = { "outcome" => "broke", "at" => "2026-12-05T12:00:00Z", "run" => "a1" }
    asked = { "outcome" => "retry", "at" => "2026-12-06T09:00:00Z", "run" => "-" }
    assert_equal :attempt, decide([candidate("puma")], ledger: { "shop:gem:puma:1.0.1" => [broke, asked] })["puma"].first
    assert_equal :parked, decide([candidate("puma")], ledger: { "shop:gem:puma:1.0.1" => [broke, asked, broke] })["puma"].first
  end

  def test_a_failed_refresh_a_person_asked_to_try_again_is_refreshed
    ledger = { "shop:gem:puma:1.0.1" => [{ "outcome" => "refresh_failed", "at" => "2026-12-05T12:00:00Z", "run" => "a1" },
                                         { "outcome" => "retry", "at" => "2026-12-06T09:00:00Z", "run" => "-" }] }
    assert_equal :refresh, decide([candidate("puma")], pulls: [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 1)], ledger: ledger)["puma"].first
  end

  def test_a_run_that_timed_out_is_parked
    ledger = { "shop:gem:puma:1.0.1" => [{ "outcome" => "timed_out", "at" => "2026-12-05T12:00:00Z", "run" => "a1" }] }
    assert_equal :parked, decide([candidate("puma")], ledger: ledger)["puma"].first
  end

  def test_held_and_tier_three_are_never_attempted
    assert_equal :held, decide([candidate("prism", nil)])["prism"].first
    assert_equal :report, decide([candidate("rails", "8.1.5", tier: 3)])["rails"].first
  end

  def test_no_more_open_pull_requests_than_the_cap
    open = (1..2).map { |n| pull(n, "open") }
    result = decide([candidate("a"), candidate("b")], pulls: open)
    assert_equal %i[attempt wait], result.values.map(&:first)
  end

  def test_gems_with_advisories_go_together_and_first
    advisory = [{ "id" => "GHSA-x" }]
    result = decide([candidate("aaa", tier: 0), candidate("rack", tier: 2, advisories: advisory), candidate("websocket-driver", tier: 2, advisories: advisory)])
    assert_equal ["rack+websocket-driver", "aaa"], result.keys
  end

  def test_a_fix_for_an_advisory_is_attempted_past_the_cap_and_nothing_else_is
    open = (30..32).map { pull(it, "open", keys: ["shop:gem:open#{it}:1.0.1"]) }
    result = decide([candidate("aaa", tier: 0), candidate("crass", tier: 2, advisories: [{ "id" => "GHSA-x" }])], pulls: open)
    assert_equal({ "crass" => :attempt, "aaa" => :wait }, result.transform_values(&:first))
    assert_match(/past the limit of 3 open pull requests, because it fixes an advisory/, result["crass"].last)
  end

  def test_a_fix_for_an_advisory_takes_no_room_from_the_others_and_says_nothing_when_there_is_room
    result = decide([candidate("crass", tier: 2, advisories: [{ "id" => "GHSA-x" }]), *%w[aaa bbb ccc ddd].map { candidate(it) }])
    assert_equal %i[attempt attempt attempt attempt wait], result.values.map(&:first)
    assert_equal "patch, runtime", result["crass"].last
  end

  def family(name, tier: 0) = candidate(name, tier: tier).merge("family" => "rspec-core+rspec-mocks+rspec-support")

  def test_a_family_goes_together_at_its_highest_tier
    decisions = Decide.call(candidates: [family("rspec-core"), candidate("puma"), family("rspec-mocks", tier: 2), candidate("uri", tier: 0)], pulls: [], ledger: {}, now: NOW)
    assert_equal [%w[uri], %w[puma], %w[rspec-core rspec-mocks]], decisions.map(&:names)
    assert_equal "a family, attempted together: rspec-core patch, runtime; rspec-mocks patch, runtime", decisions.last.reason
  end

  def test_a_family_counts_once_against_the_cap
    result = decide([family("rspec-core"), family("rspec-mocks"), candidate("puma")], pulls: [pull(1, "open"), pull(2, "open")])
    assert_equal({ "rspec-core+rspec-mocks" => :attempt, "puma" => :wait }, result.transform_values(&:first))
  end

  def test_what_cannot_be_attempted_stays_out_of_its_family
    ledger = { "shop:gem:rspec-core:1.0.1" => [{ "outcome" => "broke", "at" => "2026-12-05T12:00:00Z", "run" => "a1", "gems" => 1 }] }
    result = decide([family("rspec-core"), family("rspec-mocks"), family("rspec-support"), candidate("rspec-rails", nil)], ledger: ledger)
    assert_equal({ "rspec-mocks+rspec-support" => :attempt, "rspec-core" => :parked, "rspec-rails" => :held }, result.transform_values(&:first))
  end

  def test_a_family_that_could_not_be_done_together_is_tried_one_at_a_time_once
    tried = ->(gems, outcome = "refused") { %w[core mocks].to_h { |n| ["shop:gem:rspec-#{n}:1.0.1", [{ "outcome" => outcome, "at" => "2026-12-05T12:00:00Z", "run" => "a1", "gems" => gems }]] } }
    both = [family("rspec-core"), family("rspec-mocks")]
    assert_equal({ "rspec-core" => :attempt, "rspec-mocks" => :attempt }, decide(both, ledger: tried.(2)).transform_values(&:first))
    assert_equal({ "rspec-core" => :attempt, "rspec-mocks" => :attempt }, decide(both, ledger: tried.(2, "not_moved")).transform_values(&:first))
    assert_equal %i[parked parked], decide(both, ledger: tried.(1)).values.map(&:first)
    assert_equal %i[parked parked], decide(both, ledger: tried.(2, "broke")).values.map(&:first)
  end

  def test_a_pull_request_main_cannot_have_affected_is_brought_up_to_date_not_redone
    result = decide([candidate("puma")], pulls: [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 2, unaffected: true, affected_by: nil)])
    assert_equal [:update, "#30 is 2 commits behind main, and nothing main changed can affect it; bringing its branch up to date"], result["puma"]
  end

  def test_a_pull_request_main_could_have_affected_is_redone_and_says_why
    result = decide([candidate("puma")], pulls: [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 1, unaffected: false, affected_by: "main changed Gemfile")])
    assert_equal [:refresh, "#30 is 1 commit behind main, and main changed Gemfile; doing it again on the new main"], result["puma"]
  end

  def test_bringing_up_to_date_comes_first_and_is_outside_the_cap
    pulls = [pull(30, "open", keys: ["shop:gem:puma:1.0.1"], behind: 2, unaffected: true), pull(31, "open"), pull(32, "open")]
    decisions = Decide.call(candidates: [candidate("rack"), candidate("puma")], pulls: pulls, ledger: {}, now: NOW)
    assert_equal [[%w[puma], :update, 30], [%w[rack], :wait, nil]], decisions.map { |d| [d.names, d.action, d.pull] }
  end

  def test_an_unaffected_pull_request_is_still_left_alone_when_someone_changed_it_or_its_last_redo_failed
    key = "shop:gem:puma:1.0.1"
    changed = decide([candidate("puma")], pulls: [pull(30, "open", keys: [key], behind: 1, unaffected: true, head: "def")])
    assert_equal :skip, changed["puma"].first
    ledger = { key => [{ "outcome" => "refresh_failed", "at" => "2026-12-05T12:00:00Z", "run" => "a9" }] }
    assert_equal :parked, decide([candidate("puma")], pulls: [pull(30, "open", keys: [key], behind: 1, unaffected: true)], ledger: ledger)["puma"].first
  end

  def test_a_pull_request_main_has_overtaken_is_closed_and_leaves_its_place_free
    pulls = [pull(30, "open", keys: ["shop:gem:puma:1.0.0"], moves: ["puma"], behind: 3, on_main: ["puma 1.0.1"]), pull(31, "open"), pull(32, "open")]
    decisions = Decide.call(candidates: [candidate("rack"), candidate("uri")], pulls: pulls, ledger: {}, now: NOW)
    assert_equal [[%w[puma], :close, 30], [%w[rack], :attempt, nil], [%w[uri], :wait, nil]], decisions.map { |d| [d.names, d.action, d.pull] }
    assert_equal "#30: main already has what it proposes (puma 1.0.1)", decisions.first.reason
  end

  def test_a_newer_version_of_a_gem_is_attempted_in_the_job_that_closes_the_overtaken_pull_request
    pulls = [pull(30, "open", keys: ["shop:gem:puma:1.0.0"], moves: ["puma"], behind: 1, on_main: ["puma 1.0.0"])]
    assert_equal :attempt, decide([candidate("puma")], pulls: pulls)["puma"].first
  end

  def test_an_overtaken_pull_request_is_left_open_when_someone_changed_it_reopened_it_or_its_work_is_still_detected
    key = "shop:gem:puma:1.0.1"
    [pull(30, "open", keys: ["k"], moves: ["rack"], behind: 1, on_main: ["rack 2.0"], head: "def"),
     pull(30, "open", keys: ["k"], moves: ["rack"], behind: 1, on_main: ["rack 2.0"], closed_by_harness: true),
     pull(30, "open", keys: [key], moves: ["puma"], behind: 1, on_main: ["puma 1.0.1"]),
     pull(30, "open", keys: ["k"], moves: ["rack"], behind: 1, on_main: nil)].each do |p|
      refute_includes Decide.call(candidates: [candidate("puma")], pulls: [p], ledger: {}, now: NOW).map(&:action), :close
    end
  end
end

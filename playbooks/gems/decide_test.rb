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

  # The batch: everything routine in a project goes in one pull request.

  def routine(name, target = "1.0.1", tier: 1) = candidate(name, target, tier: tier).merge("routine" => true)
  def key(name, target = "1.0.1") = "shop:gem:#{name}:#{target}"
  def batch_pull(number, state, names, **more) = pull(number, state, keys: names.map { key(it) }, moves: names, batch: true, **more)
  def decisions(candidates, pulls: [], ledger: {}) = Decide.call(candidates: candidates, pulls: pulls, ledger: ledger, now: NOW)

  def test_everything_routine_goes_together_as_one_piece
    all = decisions([routine("uri"), candidate("puma", tier: 2), routine("rubocop", tier: 0), routine("pg")])
    batch = all.find(&:batch)

    assert_equal [%w[pg rubocop uri], :attempt], [batch.names.sort, batch.action]
    assert_match(/together as this project's batch: pg, rubocop, uri/, batch.reason)
    assert_equal [%w[puma]], (all - [batch]).map(&:names)
  end

  def test_one_routine_gem_is_still_a_batch
    batch = decisions([routine("uri")]).first

    assert_equal [%w[uri], :attempt, true], [batch.names, batch.action, batch.batch]
  end

  def test_a_gem_that_is_not_routine_never_joins_the_batch
    all = decisions([routine("uri"), candidate("puma"), candidate("rack", tier: 2, advisories: [{ "id" => "GHSA-x" }]), candidate("rails", tier: 3), candidate("json", nil)])

    assert_equal %w[uri], all.find(&:batch).names
    assert_equal({ "rack" => :attempt, "puma" => :attempt, "rails" => :report, "json" => :held }, (all.reject(&:batch)).to_h { [it.names.first, it.action] })
  end

  def test_a_family_joins_the_batch_only_when_every_member_is_routine
    whole = decisions([routine("uri"), family("rspec-core").merge("routine" => true), family("rspec-mocks").merge("routine" => true)])
    assert_equal [%w[rspec-core rspec-mocks uri]], whole.map { it.names.sort }

    mixed = decisions([routine("uri"), family("rspec-core").merge("routine" => true), family("rspec-mocks", tier: 2)])
    assert_equal [[%w[uri], true], [%w[rspec-core rspec-mocks], nil]], mixed.map { [it.names.sort, it.batch] }
  end

  def test_a_batch_counts_once_against_the_cap
    open = (1..2).map { pull(it, "open") }
    result = decisions([routine("aaa"), routine("bbb"), routine("ccc"), candidate("puma")], pulls: open)

    assert_equal [[%w[aaa bbb ccc], :attempt], [%w[puma], :wait]], result.map { [it.names.sort, it.action] }
  end

  def test_a_batch_waits_like_anything_else_when_the_cap_is_reached
    batch = decisions([routine("aaa"), routine("bbb")], pulls: (1..3).map { pull(it, "open") }).first

    assert_equal [:wait, true], [batch.action, batch.batch]
  end

  def test_a_routine_gem_that_turns_up_joins_the_open_batch_which_is_done_again
    open = batch_pull(9, "open", %w[uri pg])
    all = decisions([routine("uri"), routine("pg"), routine("rubocop", tier: 0)], pulls: [open])

    assert_equal 1, all.size
    redo_ = all.first
    assert_equal [:refresh, 9, true, %w[rubocop]], [redo_.action, redo_.pull, redo_.batch, redo_.added]
    assert_equal %w[pg rubocop uri], redo_.names.sort
    assert_match(/#9 is this project's batch; doing it again to include rubocop/, redo_.reason)
  end

  def test_a_newer_version_of_a_gem_in_the_open_batch_is_taken_into_it
    open = batch_pull(9, "open", %w[uri pg])
    redo_ = decisions([routine("uri", "1.0.2"), routine("pg")], pulls: [open]).first

    assert_equal [:refresh, 9, %w[uri]], [redo_.action, redo_.pull, redo_.added]
    assert_equal [key("pg"), key("uri", "1.0.2")], redo_.keys.sort
  end

  def test_a_newer_version_that_is_not_routine_stays_out_and_the_batch_is_left
    open = batch_pull(9, "open", %w[uri pg])
    result = decide([candidate("uri", "1.1.0", tier: 2), routine("pg")], pulls: [open])

    assert_equal({ "uri" => [:skip, "#9 already moves it"], "pg" => [:skip, "already proposed in #9"] }, result)
  end

  def test_an_open_batch_with_nothing_new_is_left_alone_or_refreshed_like_any_other
    assert_equal [[%w[pg uri], :skip]], decisions([routine("uri"), routine("pg")], pulls: [batch_pull(9, "open", %w[uri pg])]).group_by(&:action).map { |action, ds| [ds.flat_map(&:names).sort, action] }

    behind = decisions([routine("uri"), routine("pg")], pulls: [batch_pull(9, "open", %w[uri pg], behind: 2)])
    assert_equal [[%w[pg uri], :refresh, 9, true]], behind.map { [it.names.sort, it.action, it.pull, it.batch] }
    assert_nil behind.first.added
    assert_nil decisions([candidate("uri")], pulls: [pull(7, "open", keys: [key("uri")], moves: %w[uri], behind: 2)]).first.batch
  end

  def test_a_redo_to_include_a_gem_is_one_piece_with_a_refresh_main_asked_for
    open = batch_pull(9, "open", %w[uri pg], behind: 2, unaffected: true)
    all = decisions([routine("uri"), routine("pg"), routine("rubocop", tier: 0)], pulls: [open])

    assert_equal [[%w[pg rubocop uri], :refresh, 9, %w[rubocop]]], all.map { [it.names.sort, it.action, it.pull, it.added] }
  end

  def test_no_second_batch_is_opened_while_someone_else_has_changed_the_open_one
    open = batch_pull(9, "open", %w[uri], head: "def")
    result = decide([routine("uri"), routine("rubocop", tier: 0)], pulls: [open])

    assert_equal :wait, result["rubocop"].first
    assert_match(/#9 is this project's batch, and its branch was changed by someone else/, result["rubocop"].last)
    assert_equal :skip, result["uri"].first
  end

  def test_new_routine_gems_wait_while_the_open_batch_is_parked_for_a_person
    open = batch_pull(9, "open", %w[uri], behind: 1)
    ledger = { key("uri") => [{ "outcome" => "refresh_failed", "at" => "2026-12-05T10:00:00Z", "run" => "a1", "gems" => 1 }] }
    result = decide([routine("uri"), routine("rubocop", tier: 0)], pulls: [open], ledger: ledger)

    assert_equal %i[parked wait], [result["uri"].first, result["rubocop"].first]
    assert_match(/waiting for a person/, result["rubocop"].last)
  end

  def test_a_batch_that_broke_is_tried_one_gem_at_a_time_and_never_parked
    broke = ->(name) { [key(name), [{ "outcome" => "batch_broke", "at" => "2026-12-05T10:00:00Z", "run" => "a1", "gems" => 3 }]] }
    all = decisions([routine("uri"), routine("pg"), routine("rubocop", tier: 0)], ledger: %w[uri pg rubocop].to_h(&broke))

    assert_equal [%w[pg], %w[rubocop], %w[uri]], all.map(&:names).sort
    assert all.none?(&:batch)
    assert_equal %i[attempt attempt attempt], all.map(&:action)
    assert_match(/alone, since the batch broke a check in a1/, all.first.reason)
  end

  def test_gems_tried_alone_after_a_batch_broke_stay_out_of_the_next_batch_but_new_ones_form_one
    ledger = { key("uri") => [{ "outcome" => "batch_broke", "at" => "2026-12-05T10:00:00Z", "run" => "a1", "gems" => 2 }] }
    all = decisions([routine("uri"), routine("pg"), routine("rubocop", tier: 0)], ledger: ledger)

    assert_equal [[%w[pg rubocop], true], [%w[uri], nil]], all.map { [it.names.sort, it.batch] }.sort_by(&:first)
  end

  def test_a_gem_that_broke_alone_after_the_batch_is_parked_and_out_of_the_batch
    ledger = { key("uri") => [{ "outcome" => "batch_broke", "at" => "2026-12-04T10:00:00Z", "run" => "a1", "gems" => 2 },
                              { "outcome" => "broke", "at" => "2026-12-05T10:00:00Z", "run" => "a2", "gems" => 1 }] }
    result = decide([routine("uri"), routine("pg")], ledger: ledger)

    assert_equal %i[parked attempt], [result["uri"].first, result["pg"].first]
  end

  def test_closing_the_batch_turns_no_gem_down_and_buys_a_week_of_quiet
    closed = batch_pull(9, "closed", %w[uri pg], closed_at: "2026-12-03T12:00:00Z")
    batch = decisions([routine("uri"), routine("pg")], pulls: [closed]).first

    assert_equal [:wait, %w[pg uri]], [batch.action, batch.names.sort]
    assert_match(/the batch #9 was closed without merging on 2026-12-03; no new batch for 4 more days/, batch.reason)

    later = Decide.call(candidates: [routine("uri"), routine("pg")], pulls: [closed], ledger: {}, now: Time.parse("2026-12-10T12:00:01Z")).first
    assert_equal [:attempt, true], [later.action, later.batch]
  end

  def test_closing_a_single_pull_request_still_turns_that_version_down
    closed = pull(9, "closed", keys: [key("uri")], moves: %w[uri], closed_at: "2026-12-03T12:00:00Z")

    assert_equal [:skip, "#9 was closed without merging; not proposing this version again"], decide([routine("uri")], pulls: [closed])["uri"]
  end

  def test_a_batch_the_harness_closed_because_main_overtook_it_buys_no_quiet
    closed = batch_pull(9, "closed", %w[uri], closed_at: "2026-12-05T12:00:00Z", closed_by_harness: true)

    assert_equal :attempt, decisions([routine("rubocop", tier: 0)], pulls: [closed]).first.action
  end

  def test_a_single_pull_request_already_open_for_a_routine_gem_is_left_to_finish
    open = pull(7, "open", keys: [key("uri")], moves: %w[uri])
    result = decisions([routine("uri"), routine("pg")], pulls: [open])

    assert_equal [[%w[pg], :attempt, true], [%w[uri], :skip, nil]], result.map { [it.names, it.action, it.batch] }.sort_by(&:first)
  end

  def test_without_the_routine_fact_nothing_is_batched
    assert decisions([candidate("uri"), candidate("pg", tier: 0)]).none?(&:batch)
  end

  # An open pull request whose gem has a newer version on offer.

  def older(number, name, version = "1.0.0", **more) = pull(number, "open", keys: [key(name, version)], moves: [name], **more)

  def test_a_pull_request_a_newer_version_has_overtaken_is_closed_and_the_newer_one_attempted_in_its_place
    all = decisions([candidate("date")], pulls: [older(62, "date"), pull(63, "open"), pull(64, "open")])

    assert_equal [[:close, 62, ["date 1.0.1"]], [:attempt, nil, nil]], all.map { [it.action, it.pull, it.newer] }
    assert_equal "#62: a newer version is out (date 1.0.1)", all.first.reason
    assert_equal %w[date], all.first.names
  end

  def test_the_newer_version_takes_the_place_it_freed_ahead_of_whatever_else_is_waiting
    all = decisions([candidate("aaa", tier: 0), candidate("pagy", tier: 2), candidate("bbb", tier: 0)], pulls: [older(43, "pagy"), pull(49, "open"), pull(50, "open")])

    assert_equal [[%w[pagy], :close], [%w[pagy], :attempt], [%w[aaa], :wait], [%w[bbb], :wait]], all.map { [it.names, it.action] }
  end

  def test_it_is_left_when_the_newer_version_could_not_be_attempted_today
    held = candidate("date", nil)
    report = candidate("date", tier: 3)
    parked = { key("date") => [{ "outcome" => "broke", "at" => "2026-12-05T10:00:00Z", "run" => "a1", "gems" => 1 }] }

    assert_equal [[%w[date], :held]], decisions([held], pulls: [older(62, "date")]).map { [it.names, it.action] }
    assert_equal [[%w[date], :report]], decisions([report], pulls: [older(62, "date")]).map { [it.names, it.action] }
    assert_equal [:skip, "#62 already moves it"], decide([candidate("date")], pulls: [older(62, "date")], ledger: parked)["date"]
  end

  def test_it_is_left_when_someone_else_changed_its_branch_or_a_person_reopened_it
    assert_equal [:skip, "#62 already moves it"], decide([candidate("date")], pulls: [older(62, "date", head: "def")])["date"]
    assert_equal [:skip, "#62 already moves it"], decide([candidate("date")], pulls: [older(62, "date", closed_by_harness: true)])["date"]
    assert_equal [:skip, "#62 already moves it"], decide([candidate("date")], pulls: [older(62, "date", harness_head: nil)])["date"]
  end

  def test_it_is_left_when_part_of_what_it_proposes_is_still_the_target
    family = pull(31, "open", keys: [key("phlex", "1.0.0"), key("phlex-rails")], moves: %w[phlex phlex-rails])
    result = decide([candidate("phlex"), candidate("phlex-rails")], pulls: [family])

    assert_equal [:skip, "#31 already moves it"], result["phlex"]
    assert_equal [:skip, "already proposed in #31"], result["phlex-rails"]
  end

  def test_a_family_whose_every_gem_has_a_newer_version_is_closed_as_one
    family = pull(31, "open", keys: [key("phlex", "1.0.0"), key("phlex-rails", "1.0.0")], moves: %w[phlex phlex-rails])
    all = decisions([candidate("phlex"), candidate("phlex-rails")], pulls: [family])

    assert_equal [[:close, 31, ["phlex 1.0.1", "phlex-rails 1.0.1"]]], all.select { it.action == :close }.map { [it.action, it.pull, it.newer] }
    assert_equal %i[attempt attempt], all.reject { it.action == :close }.map(&:action)
  end

  def test_it_is_left_when_a_gem_it_proposes_is_no_longer_found_at_all
    assert_empty decisions([candidate("puma")], pulls: [older(62, "date")]).select { it.action == :close }
  end

  def test_the_batch_is_never_closed_for_a_newer_version_it_is_done_again
    all = decisions([routine("uri", "1.0.2")], pulls: [batch_pull(9, "open", %w[uri])])

    assert_equal [[:refresh, 9]], all.map { [it.action, it.pull] }
  end

  def test_a_pull_request_the_harness_closed_is_not_a_person_turning_the_version_down
    closed = pull(62, "closed", keys: [key("date")], moves: %w[date], closed_by_harness: true)

    assert_equal :attempt, decide([candidate("date")], pulls: [closed])["date"].first
    assert_equal :skip, decide([candidate("date")], pulls: [closed.merge(closed_by_harness: false)])["date"].first
  end

  def test_main_having_it_already_comes_before_a_newer_version
    overtaken = older(62, "date", on_main: ["date 1.0.0"])
    all = decisions([candidate("date")], pulls: [overtaken])

    assert_equal ["#62: main already has what it proposes (date 1.0.0)", nil], [all.first.reason, all.first.newer]
  end

  # Closed for a newer version only when the newer version is worked on in the same turn.

  def closes(all) = all.select { it.action == :close }.map(&:pull)

  def test_it_is_left_open_while_the_batch_its_newer_version_would_join_is_waiting
    someone_pushed = batch_pull(70, "open", %w[uri], head: "a-persons-commit")
    closed_this_week = batch_pull(70, "closed", %w[uri], closed_at: (NOW - 2 * 86_400).iso8601)

    [someone_pushed, closed_this_week].each do |batch|
      all = decisions([routine("puma")], pulls: [older(62, "puma"), batch])
      assert_empty closes(all), batch[:state]
      assert_equal [[%w[puma], :skip, "#62 already moves it"]], all.map { [it.names, it.action, it.reason] }
    end
  end

  def test_it_is_closed_when_its_newer_version_goes_into_the_batch
    opened = decisions([routine("puma")], pulls: [older(62, "puma")])
    assert_equal [[:close, nil], [:attempt, true]], opened.map { [it.action, it.batch] }

    joined = decisions([routine("puma"), routine("uri")], pulls: [older(62, "puma"), batch_pull(70, "open", %w[uri])])
    assert_equal [62], closes(joined)
    assert_equal [[:refresh, 70, %w[puma]]], joined.reject { it.action == :close || it.action == :skip }.map { [it.action, it.pull, it.added] }
  end

  def test_it_is_left_open_when_closing_it_would_still_leave_no_room_under_the_cap
    all = decisions([candidate("puma", tier: 2)], pulls: [older(62, "puma"), pull(63, "open"), pull(64, "open"), pull(65, "open")])

    assert_empty closes(all)
    assert_equal [:skip], all.map(&:action)
  end

  def test_it_is_left_open_when_the_jobs_allowance_is_used_up_before_its_newer_version
    behind = [pull(63, "open", keys: [key("aaa")], behind: 1), pull(64, "open", keys: [key("bbb")], behind: 1)]
    candidates = [candidate("puma", tier: 2), candidate("aaa", tier: 2), candidate("bbb", tier: 2)]

    two = Decide.call(candidates: candidates, pulls: [older(62, "puma"), *behind], ledger: {}, now: NOW)
    assert_empty closes(two)
    assert_equal %i[refresh refresh skip], two.map(&:action)

    three = Decide.call(candidates: candidates, pulls: [older(62, "puma"), *behind], ledger: {}, now: NOW, allowance: 3)
    assert_equal [62], closes(three)
    assert_equal [:close, :refresh, :refresh, :attempt], three.map(&:action)

    assert_empty closes(Decide.call(candidates: [candidate("puma")], pulls: [older(62, "puma")], ledger: {}, now: NOW, allowance: 0))
  end

  def test_one_left_open_takes_the_place_another_ones_newer_version_needed
    # Two such pull requests and one other open. Closing both leaves room for both newer versions.
    both = decisions([candidate("aaa", tier: 2), candidate("bbb", tier: 2)], pulls: [older(61, "aaa"), older(62, "bbb"), pull(63, "open")])
    assert_equal [61, 62], closes(both).sort

    # With the allowance at one, only the first is replaced, and the other stays open.
    one = Decide.call(candidates: [candidate("aaa", tier: 2), candidate("bbb", tier: 2)], pulls: [older(61, "aaa"), older(62, "bbb"), pull(63, "open")], ledger: {}, now: NOW, allowance: 1)
    assert_equal [61], closes(one)
    assert_equal [[%w[aaa], :close], [%w[aaa], :attempt], [%w[bbb], :skip]], one.map { [it.names, it.action] }
  end

  def test_a_pull_request_for_two_gems_is_left_open_unless_both_newer_versions_are_worked_on
    family = pull(31, "open", keys: [key("phlex", "1.0.0"), key("phlex-rails", "1.0.0")], moves: %w[phlex phlex-rails])
    candidates = [candidate("phlex", tier: 2), candidate("phlex-rails", tier: 2)].map { it.merge("family" => "phlex") }
    # Tried together and came to nothing, so each is now tried alone: two pieces of work.
    apart = candidates.to_h { [it["key"], [{ "outcome" => "not_moved", "at" => "2026-12-05T10:00:00Z", "run" => "a1", "gems" => 2 }]] }

    assert_equal [31], closes(Decide.call(candidates: candidates, pulls: [family], ledger: apart, now: NOW, allowance: 2))
    assert_empty closes(Decide.call(candidates: candidates, pulls: [family], ledger: apart, now: NOW, allowance: 1))
  end

  def test_a_batch_of_one_gem_that_broke_gets_its_turn_as_a_single_upgrade_and_is_then_parked
    broke = [{ "outcome" => "batch_broke", "at" => "2026-12-05T10:00:00Z", "run" => "a1", "gems" => 1 }]
    alone = decisions([routine("puma")], ledger: { key("puma") => broke }).first

    assert_equal [:attempt, nil], [alone.action, alone.batch]
    assert_equal "patch, runtime; alone, since the batch broke a check in a1", alone.reason

    # Alone it breaks again, and no repair comes of it: now it waits for a person.
    again = broke + [{ "outcome" => "broke", "at" => "2026-12-05T11:00:00Z", "run" => "a2", "gems" => 1 }]
    assert_equal [:parked, "broke in a2; needs a person"], decide([routine("puma")], ledger: { key("puma") => again })["puma"]
  end
end

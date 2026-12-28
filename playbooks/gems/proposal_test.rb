# frozen_string_literal: true

#   ruby playbooks/gems/proposal_test.rb

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "proposal"

# What a pull request for several gems is called.
class ProposalTest < Minitest::Test
  def proposal(names)
    moves = names.map { |n| { "name" => n, "from" => "3.13.6", "to" => "3.13.7", "why" => "planned" } } + [{ "name" => "diff-lcs", "from" => "1.0", "to" => "1.1", "why" => "forced" }]
    Proposal.allocate.tap do |p|
      p.instance_variable_set(:@plan, { "gems" => names.map { |n| { "name" => n, "key" => "shop:gem:#{n}:3.13.7", "advisories" => [] } } })
      p.instance_variable_set(:@guards, { "moves" => moves })
    end
  end

  def test_names_every_gem_of_a_family
    two = proposal(%w[phlex phlex-rails])
    assert_equal "Bump phlex from 3.13.6 to 3.13.7 and phlex-rails from 3.13.6 to 3.13.7", two.title
    assert_equal "gem-phlex-3.13.7-phlex-rails-3.13.7", two.topic
    assert_equal %w[shop:gem:phlex:3.13.7 shop:gem:phlex-rails:3.13.7], two.keys
  end

  def test_a_large_family_still_fits
    many, others = [12, 13].map { |n| proposal((1..n).map { |i| "aws-sdk-service#{i}" }) }
    assert_equal "Bump aws-sdk-service1 from 3.13.6 to 3.13.7 and 11 gems that go with it", many.title
    assert_match(/\Agem-aws-sdk-service1-3.13.7-and-11-more-\h{8}\z/, many.topic)
    refute_equal many.topic[-8..], others.topic[-8..]
  end
end

# The project's batch, built from a run's record on disk as the gate builds it.
class BatchProposalTest < Minitest::Test
  GEMS = { "uri" => ["1.1.3", "1.1.4", %w[default]], "rubocop" => ["1.93.0", "1.94.0", %w[development test]], "puma" => ["8.2.0", "8.2.1", %w[default production]] }.freeze

  # A run directory holding what a clean attempt leaves behind.
  def run_dir(batch: true, gems: GEMS, extra_moves: [])
    dir = File.join(Dir.mktmpdir, "a20261228-120000")
    FileUtils.mkdir_p(%w[gates-before gates-after].map { File.join(dir, it) })
    plan = gems.map { |name, (from, to, groups)| { "name" => name, "key" => "shop:gem:#{name}:#{to}", "installed" => from, "target" => to, "groups" => groups, "tier" => 1, "tier_reasons" => ["patch, runtime"], "advisories" => [] } }
    moves = gems.map { |name, (from, to, _)| { "name" => name, "from" => from, "to" => to, "why" => "planned", "distance" => from.split(".")[1] == to.split(".")[1] ? "patch" : "minor" } } + extra_moves
    { "plan.json" => { "gems" => plan, "batch" => batch, "tier" => 1, "detected_at" => "2026-12-28T10:00:00Z" },
      "guards.json" => { "passed" => true, "tier" => 1, "tier_raised_because" => [], "files" => ["Gemfile.lock"], "moves" => moves, "guards" => [{ "guard" => "only allowed files changed", "passed" => true }] },
      "attempt.json" => { "outcome" => "clean" }, "project.json" => { "not_verified" => ["Payments"] } }.each { |name, data| File.write(File.join(dir, name), JSON.generate(data)) }
    File.write(File.join(dir, "base-commit"), "0123456789abcdef\n")
    %w[before after].each { |at| File.write(File.join(dir, "gates-#{at}/rspec.result"), "pass\n"); File.write(File.join(dir, "gates-#{at}/rspec.txt"), "12 examples, 0 failures\n") }
    dir
  end

  def test_a_batch_is_named_for_what_it_is_and_marked
    batch = Proposal.new(run_dir)

    assert_equal "Routine gem updates: 3 gems", batch.title
    assert_equal "gems-routine-a20261228-120000", batch.topic
    assert_includes batch.body, "<!-- harness-batch -->"
    assert_equal %w[shop:gem:uri:1.1.4 shop:gem:rubocop:1.94.0 shop:gem:puma:8.2.1], batch.keys
    refute batch.draft?
    assert_equal "Routine gem updates: 1 gem", Proposal.new(run_dir(gems: GEMS.slice("uri"))).title
  end

  def test_the_body_is_a_table_of_every_gem_with_runtime_gems_first
    body = Proposal.new(run_dir(extra_moves: [{ "name" => "nio4r", "from" => "2.7.5", "to" => "2.7.6", "why" => "forced", "distance" => "patch" }])).body
    rows = body.lines.grep(/^\| \[/).map(&:strip)

    assert_equal ["| [`puma`](https://rubygems.org/gems/puma/versions/8.2.1) | 8.2.0 | 8.2.1 | patch | runtime |",
                  "| [`uri`](https://rubygems.org/gems/uri/versions/1.1.4) | 1.1.3 | 1.1.4 | patch | runtime |",
                  "| [`rubocop`](https://rubygems.org/gems/rubocop/versions/1.94.0) | 1.93.0 | 1.94.0 | minor | development or test |"], rows
    assert_includes body, "Moved with them:\n\n- `nio4r` 2.7.5 → 2.7.6 (forced)"
    assert_match(/^\*\*Tier 1\*\*: patch, runtime\. Needs a person to merge it\.$/, body)
    assert_includes body, "<!-- harness-move: nio4r 2.7.6 -->"
  end

  def test_a_pull_request_that_is_not_a_batch_has_no_mark_and_keeps_its_list
    single = Proposal.new(run_dir(batch: false, gems: GEMS.slice("uri")))

    refute_includes single.body, "harness-batch"
    assert_includes single.body, "- `uri` 1.1.3 → 1.1.4 (planned)"
    assert_equal ["Bump uri from 1.1.3 to 1.1.4", "gem-uri-1.1.4"], [single.title, single.topic]
  end

  def test_a_batch_done_again_says_what_joined_it_what_is_newer_and_what_left
    body = Proposal.new(run_dir).body(previous: { "uri" => "1.1.3", "puma" => "8.2.1", "pg" => "1.7.2" }, now: Time.utc(2026, 12, 29, 9))

    assert_includes body, "Done again on 2026-12-29: added `rubocop` 1.94.0; now a newer version of `uri` 1.1.3 → 1.1.4; no longer includes `pg`."
    assert_includes Proposal.new(run_dir).body(previous: GEMS.transform_values { it[1] }, now: Time.utc(2026, 12, 29)), "Done again on 2026-12-29: the same gems, on a newer main."
    refute_includes Proposal.new(run_dir).body, "Done again"
  end

  def test_only_a_batch_may_replace_the_batch_and_a_batch_replaces_nothing_else
    was_batch = "<!-- harness-key: shop:gem:uri:1.1.3 -->\n<!-- harness-batch -->"
    was_single = "<!-- harness-key: shop:gem:uri:1.1.4 -->"
    batch, single = Proposal.new(run_dir), Proposal.new(run_dir(batch: false, gems: GEMS.slice("uri")))

    assert_nil batch.refusal_to_replace(was_batch) # with different gems than before: that is what a redo of a batch is
    assert_match(/this run is a batch, and it is not the project's batch/, batch.refusal_to_replace(was_single))
    assert_match(/it is the project's batch, and this run is not a batch/, single.refusal_to_replace(was_batch.sub("1.1.3", "1.1.4")))
    assert_nil single.refusal_to_replace(was_single)
    assert_match(/it isn't for shop:gem:uri:1.1.4/, single.refusal_to_replace("<!-- harness-key: shop:gem:uri:1.1.3 -->"))
    assert_match(/it isn't for/, single.refusal_to_replace(nil))
  end

  def test_a_batch_whose_guards_failed_or_that_was_planted_is_refused_like_any_other
    dir = run_dir
    File.write(File.join(dir, "planted"), "x")
    assert_match(/planted for a test/, assert_raises(Proposal::Refused) { Proposal.new(dir) }.message)

    dir = run_dir
    File.write(File.join(dir, "guards.json"), JSON.generate("passed" => false, "guards" => [{ "guard" => "a batch holds only routine gems", "passed" => false }]))
    assert_match(/the guards failed: a batch holds only routine gems/, assert_raises(Proposal::Refused) { Proposal.new(dir) }.message)
  end
end

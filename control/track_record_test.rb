# frozen_string_literal: true

#   ruby control/track_record_test.rb

require "minitest/autorun"
require_relative "github_app"
require_relative "track_record"

class HarnessTrackTest < Minitest::Test
  PULL = { number: 7, head: "bbb2222", harness_head: "aaa1111", base: "base00", merge_commit: "ccc3333", moved_to: { "uri" => "1.1.3" } }.freeze
  BOT = "h[bot]"

  def commit(author, committer = author) = { "author" => { "login" => author }, "committer" => { "login" => committer } }
  def diff(*lines, at: 1) = { "files" => [{ "filename" => "Gemfile.lock", "patch" => "@@ -#{at},3 +#{at},3 @@\n     ast (2.4.3)\n#{lines.join("\n")}" }] }

  def edited(pull = PULL, commits: [commit(BOT, "dana")], left: nil, merged: nil)
    answers = { "pulls/7/commits?per_page=100" => commits, "compare/base00...aaa1111" => left, "compare/base00...bbb2222" => merged }
    HarnessTrack.edited?(->(path) { answers.fetch(path) || raise(GithubApp::Error.new("gone", 404)) }, pull, bot: BOT)
  end

  def test_left_as_the_harness_pushed_it
    assert_equal false, edited(PULL.merge(head: "aaa1111"), commits: nil)
    assert_equal false, edited(PULL.merge(harness_head: nil), commits: [commit(BOT)])
  end

  def test_rebasing_it_or_merging_main_in_is_not_editing_it
    same = ["-    uri (1.1.2)", "+    uri (1.1.3)"]
    assert_equal false, edited(left: diff(*same), merged: diff(*same, at: 40))
  end

  def test_changing_what_it_does_is
    assert_equal true, edited(left: diff("+    uri (1.1.3)"), merged: diff("+    uri (1.1.4)"))
  end

  def test_does_not_guess
    assert_nil edited(PULL.merge(harness_head: nil)) # rebased by a person, and nothing says from what
    assert_nil edited(left: nil, merged: diff("+a"))
    assert_nil edited(left: { "files" => [{ "filename" => "big" }] }, merged: diff("+a"))
  end

  def reverted(*messages) = HarnessTrack.reverted_by(PULL, messages, repo: "o/r")

  def test_finds_a_revert_by_commit_or_by_number
    assert_equal 'Revert "Bump uri"', reverted("Other", "Revert \"Bump uri\"\n\nThis reverts commit ccc3333, reversing\nchanges made to 111.")
    assert_equal "Undo", reverted("Undo\n\nReverts o/r#7")
    assert_nil reverted("Reverts o/r#70", "Reverts other/r#7", "Revert it\n\nThis reverts commit ddd4444.", "Mentions #7 and ccc3333")
  end

  def test_finds_a_gem_moved_back
    lock = ->(line) { "GEM\n  specs:\n    ast (2.4.3)\n#{line}" }
    assert_equal ["uri 1.1.2, after 1.1.3"], HarnessTrack.moved_back(PULL, lock.("    uri (1.1.2)\n"))
    ["    uri (1.1.3)\n", "    uri (1.2.0-x86_64-linux)\n", ""].each { |line| assert_empty HarnessTrack.moved_back(PULL, lock.(line)) }
  end

  def test_one_main_had_overtaken_was_not_turned_down
    closed = PULL.merge(closed_at: "2026-12-10T16:39:08Z")
    at_the_time = ->(version) { { "commits?until=2026-12-10T16:39:08Z&per_page=1" => [{ "sha" => "eee" }], "contents/Gemfile.lock?ref=eee" => { "content" => Base64.encode64("GEM\n  specs:\n    uri (#{version})\n") } } }
    assert_equal [false, true, true], %w[1.1.2 1.1.3 1.2.0].map { |v| HarnessTrack.overtaken?(->(path) { at_the_time.(v).fetch(path) }, closed) }
    refute HarnessTrack.overtaken?(->(_) { flunk "asked" }, closed.merge(moved_to: {}))
  end

  def test_reads_every_page_of_commits
    pages = { 1 => Array.new(100) { { "commit" => { "message" => "a" } } }, 2 => [{ "commit" => { "message" => "b" } }] }
    assert_equal 101, HarnessTrack.messages(->(path) { pages.fetch(path[/page=(\d+)\z/, 1].to_i) }, since: "x").size
  end
end

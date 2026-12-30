# frozen_string_literal: true

#   ruby gate/pulls_test.rb

require "minitest/autorun"
require "json"
require_relative "github_app"
require_relative "pulls"

class HarnessPullsTest < Minitest::Test
  # Stands in for the App: answers each request from a table and remembers what was asked.
  class FakeApp
    Token = Struct.new(:value)
    attr_reader :asked, :permissions

    def initialize(answers) = (@answers, @asked, @permissions = answers, [], [])

    def token_for(owner:, repo:, permissions: :write)
      @permissions << permissions
      Token.new("t")
    end

    def default_branch(owner:, repo:, auth:) = "trunk"

    def bot_login = BOT

    def request(method, path, auth:, body: nil)
      @asked << [method, path.sub("/repos/o/r/", ""), body]
      answer = @answers.fetch([method, path.sub("/repos/o/r/", "")])
      answer.is_a?(Exception) ? raise(answer) : answer
    end
  end

  BODY = "## Bump uri\n\nRun `a1` · no model, $0\n\n<!-- harness-key: r:gem:uri:1.0.1 -->\n<!-- harness-move: uri 1.0.1 -->\n<!-- harness-head: aaa111 -->\n"

  BOT = "acme-harness[bot]"

  def api_pull(body: BODY, sha: "aaa111", state: "open", user: BOT, from: "o/r")
    { "number" => 7, "title" => "Bump uri", "html_url" => "u", "state" => state, "body" => body, "user" => { "login" => user },
      "head" => { "ref" => "harness/gem-uri-1.0.1", "sha" => sha, "repo" => from && { "full_name" => from } }, "base" => { "repo" => { "full_name" => "o/r" } } }
  end

  def lock(gems) = { "content" => Base64.encode64("GEM\n  specs:\n#{gems.map { |n, v| "    #{n} (#{v})\n" }.join}") }

  def fetch(main_files:, behind: 2, locks: {})
    app = FakeApp.new({
      [:get, "pulls?state=all&per_page=100&page=1"] => [api_pull, api_pull.merge("head" => { "ref" => "dana/other", "sha" => "x" })],
      [:get, "compare/trunk...harness%2Fgem-uri-1.0.1"] => { "behind_by" => behind, "merge_base_commit" => { "sha" => "base00" }, "base_commit" => { "sha" => "main99" },
                                                            "files" => [{ "filename" => "Gemfile.lock" }] },
      [:get, "compare/base00...main99"] => { "files" => main_files.map { |f| { "filename" => f } } }
    }.merge(locks.to_h { |ref, gems| [[:get, "contents/Gemfile.lock?ref=#{ref}"], lock(gems)] }))
    pulls = HarnessPulls.fetch(app, owner: "o", repo: "r")
    assert_equal 1, pulls.size
    [pulls.first, app]
  end

  def test_a_pull_request_level_with_main_is_read_no_further
    pull, app = fetch(main_files: [], behind: 0)
    assert_equal [0, nil], [pull[:behind], pull[:unaffected]]
    assert_equal 2, app.asked.size
    assert_equal [{ pull_requests: "read", contents: "read" }], app.permissions
  end

  def test_main_changing_only_other_files_leaves_it_unaffected
    pull, = fetch(main_files: %w[app/models/user.rb])
    assert_equal [2, true, nil, "main99"], pull.values_at(:behind, :unaffected, :affected_by, :main)
  end

  def test_main_changing_the_gemfile_affects_it
    same = { "uri" => "1.0.0" }
    pull, = fetch(main_files: %w[Gemfile Gemfile.lock], locks: { "base00" => same, "main99" => same, "aaa111" => { "uri" => "1.0.1" } })
    assert_equal [false, "main changed Gemfile", nil], pull.values_at(:unaffected, :affected_by, :on_main)
  end

  def test_the_lockfiles_are_read_at_the_three_commits_and_compared
    locks = { "base00" => { "uri" => "1.0.0", "pg" => "1.5.0" }, "main99" => { "uri" => "1.0.0", "pg" => "1.5.1" }, "aaa111" => { "uri" => "1.0.1", "pg" => "1.5.0" } }
    assert_equal true, fetch(main_files: %w[Gemfile.lock], locks: locks).first[:unaffected]
    locks["main99"] = { "uri" => "1.0.2", "pg" => "1.5.0" }
    assert_equal "main moved uri, which it moves too", fetch(main_files: %w[Gemfile.lock], locks: locks).first[:affected_by]
  end

  PULL = { number: 7, branch: "harness/gem-uri-1.0.1", head: "aaa111", main: "main99abcdef" }.freeze
  MERGED = { "sha" => "ccc333", "parents" => [{ "sha" => "aaa111" }, { "sha" => "main99abcdef" }] }.freeze

  def update(current: api_pull, merged: MERGED)
    app = FakeApp.new({ [:get, "pulls/7"] => current, [:post, "merges"] => merged, [:patch, "pulls/7"] => {} })
    [HarnessPulls.update(app, owner: "o", repo: "r", pull: PULL, now: Time.utc(2026, 12, 11)), app]
  end

  def test_update_merges_the_main_that_was_read_and_records_the_new_head
    result, app = update
    assert_equal [:updated, "ccc333"], result
    _, _, merge = app.asked.find { |method, path,| [method, path] == [:post, "merges"] }
    assert_equal ["harness/gem-uri-1.0.1", "main99abcdef"], merge.values_at(:base, :head)
    body = app.asked.last.last[:body]
    assert_includes body, "<!-- harness-head: ccc333 -->"
    refute_includes body, "aaa111"
    assert_includes body, "Brought up to date with `main` at `main99a` on 2026-12-11 without redoing the work"
    assert_operator body.index("Brought up to date"), :<, body.index("<!-- harness-key")
  end

  def test_a_second_update_replaces_the_first_note
    once = update.last.asked.last.last[:body]
    twice = update(current: api_pull(body: once, sha: "ccc333"), merged: MERGED).first
    assert_equal :left, twice.first # PULL still says aaa111: what was read is no longer what is there

    app = FakeApp.new({ [:get, "pulls/7"] => api_pull(body: once, sha: "ccc333"), [:patch, "pulls/7"] => {},
                        [:post, "merges"] => { "sha" => "ddd444", "parents" => [{ "sha" => "ccc333" }, { "sha" => "main99abcdef" }] } })
    HarnessPulls.update(app, owner: "o", repo: "r", pull: PULL.merge(head: "ccc333"), now: Time.utc(2026, 12, 12))
    body = app.asked.last.last[:body]
    assert_equal 1, body.scan("Brought up to date").size
    assert_includes body, "on 2026-12-12"
  end

  def test_a_conflict_changes_nothing
    result, app = update(merged: GithubApp::Error.new("GitHub POST /merges: 409 Merge conflict", 409))
    assert_equal [:conflict], result
    assert_nil app.asked.find { |method,| method == :patch }
  end

  def test_any_other_refusal_is_raised
    assert_raises(GithubApp::Error) { update(merged: GithubApp::Error.new("GitHub POST /merges: 502", 502)) }
  end

  def test_whether_main_already_has_it_is_read_from_the_lockfiles_and_only_when_main_changed_the_lockfile
    locks = { "base00" => { "uri" => "1.0.0" }, "main99" => { "uri" => "1.0.1" }, "aaa111" => { "uri" => "1.0.1" } }
    pull, app = fetch(main_files: %w[Gemfile.lock], locks: locks)
    assert_equal ["uri 1.0.1"], pull[:on_main]
    assert_equal 3, app.asked.count { |_, path,| path.start_with?("contents/") } # each lockfile is read once
    assert_nil fetch(main_files: %w[README.md]).first[:on_main]
  end

  def test_close_closes_it_and_says_why_in_the_body
    app = FakeApp.new({ [:get, "pulls/7"] => api_pull, [:patch, "pulls/7"] => {} })
    result = HarnessPulls.close(app, owner: "o", repo: "r", pull: PULL.merge(on_main: ["uri 1.0.1"]), now: Time.utc(2026, 12, 11))
    assert_equal [:closed], result
    assert_equal [{ pull_requests: "write" }], app.permissions
    patch = app.asked.last.last
    assert_equal "closed", patch[:state]
    assert_includes patch[:body], "Closed by the harness on 2026-12-11: `main` already has what this proposes (`uri 1.0.1`)."
    assert HarnessPulls.parse(api_pull(body: patch[:body], state: "closed"))[:closed_by_harness]
    refute HarnessPulls.parse(api_pull(state: "closed"))[:closed_by_harness]
  end

  def test_close_for_a_newer_version_says_which_and_is_read_back_as_that
    app = FakeApp.new({ [:get, "pulls/7"] => api_pull, [:patch, "pulls/7"] => {} })
    assert_equal [:closed], HarnessPulls.close(app, owner: "o", repo: "r", pull: PULL.merge(newer: ["uri 1.0.2"]), now: Time.utc(2026, 12, 28))
    patch = app.asked.last.last

    assert_includes patch[:body], "Closed by the harness on 2026-12-28: a newer version is out (`uri 1.0.2`), which the harness proposes in place of this."
    closed = HarnessPulls.parse(api_pull(body: patch[:body], state: "closed"))
    assert_equal [true, "newer"], closed.values_at(:closed_by_harness, :closed_because)
    assert_nil HarnessPulls.parse(api_pull(state: "closed"))[:closed_because]
  end

  def test_close_leaves_a_pull_request_that_is_not_as_it_was_read
    [api_pull(sha: "bbb222"), api_pull(state: "closed"), api_pull(body: "no marker")].each do |current|
      app = FakeApp.new({ [:get, "pulls/7"] => current })
      assert_equal :left, HarnessPulls.close(app, owner: "o", repo: "r", pull: PULL.merge(on_main: ["uri 1.0.1"])).first
      assert_equal [:get], app.asked.map(&:first)
    end
  end

  def test_a_branch_that_is_not_as_the_harness_left_it_is_not_touched
    [api_pull(sha: "bbb222"), api_pull(state: "closed"), api_pull(body: "no marker")].each do |current|
      result, app = update(current: current)
      assert_equal :left, result.first
      assert_equal [:get], app.asked.map(&:first)
    end
  end

  def test_a_push_during_the_merge_is_not_passed_off_as_the_harnesss
    result, app = update(merged: { "sha" => "ccc333", "parents" => [{ "sha" => "someone" }, { "sha" => "main99abcdef" }] })
    assert_equal [:left, "its branch was pushed to while it was being brought up to date"], result
    assert_nil app.asked.find { |method,| method == :patch }
  end

  def test_reads_which_run_made_it_and_whether_main_was_merged_in
    body = BODY.sub("`a1`", "`a20261216-154014`")
    note = "Brought up to date with `main` at `52fd180` on 2026-12-12 without redoing the work: nothing.\n\n"
    assert_equal ["a20261216-154014", false], HarnessPulls.parse(api_pull(body:)).values_at(:run, :brought_up_to_date)
    assert_equal ["a20261216-154014", true], HarnessPulls.parse(api_pull(body: body.sub("<!--", "#{note}<!--"))).values_at(:run, :brought_up_to_date)
  end

  # Making an open pull request a draft, when doing it again raised its tier.

  def draft(answer, pull: { "node_id" => "PR_abc", "draft" => false })
    @app = FakeApp.new({ [:post, "/graphql"] => answer })
    HarnessPulls.make_draft(@app, pull: pull, auth: "t")
  end

  def test_make_draft_asks_github_to_convert_it_by_its_node_id
    assert_equal [:draft], draft({ "data" => { "convertPullRequestToDraft" => { "pullRequest" => { "isDraft" => true } } } })
    assert_equal 1, @app.asked.size
    method, path, body = @app.asked.first
    assert_equal [:post, "/graphql"], [method, path]
    assert_includes body[:query], "convertPullRequestToDraft(input: { pullRequestId: $id })"
    assert_equal({ id: "PR_abc" }, body[:variables])
  end

  def test_make_draft_leaves_one_that_already_is_a_draft_alone
    assert_equal [:draft], draft(nil, pull: { "node_id" => "PR_abc", "draft" => true })
    assert_empty @app.asked
  end

  def test_make_draft_says_why_when_github_will_not
    refused = { "data" => { "convertPullRequestToDraft" => nil }, "errors" => [{ "message" => "Resource not accessible by integration" }] }
    assert_equal [:left, "Resource not accessible by integration"], draft(refused)
    assert_equal [:left, "GitHub didn't say why"], draft({ "data" => { "convertPullRequestToDraft" => { "pullRequest" => { "isDraft" => false } } } })
    assert_equal [:left, "GitHub POST: 502"], draft(RuntimeError.new("GitHub POST: 502"))
    assert_equal :left, draft({ "data" => {} }, pull: { "draft" => false }).first # no node id to ask with
  end

  # Every page of the list is read.

  def paged(everything)
    @paths = []
    lambda do |path|
      @paths << path
      everything.each_slice(100).to_a[path[/[?&]page=(\d+)/, 1].to_i - 1] || []
    end
  end

  def test_list_reads_past_the_first_hundred_pull_requests
    others = (2..101).map { |n| api_pull.merge("number" => n, "head" => { "ref" => "dana/feature-#{n}", "sha" => "x", "repo" => { "full_name" => "o/r" } }) }
    old = api_pull.merge("number" => 1, "state" => "closed")
    pulls = HarnessPulls.list(paged(others.reverse + [old]), bot: BOT) # newest first, as GitHub lists them

    assert_equal [[1, "closed"]], pulls.map { it.values_at(:number, :state) }
    assert_equal %w[pulls?state=all&per_page=100&page=1 pulls?state=all&per_page=100&page=2], @paths
  end

  def test_list_stops_at_a_page_that_is_not_full_and_asks_for_one_more_after_a_full_one
    HarnessPulls.list(paged([api_pull] * 99), bot: BOT)
    assert_equal 1, @paths.size

    HarnessPulls.list(paged([api_pull] * 100), bot: BOT) # exactly full: only the next page says it was the last
    assert_equal 2, @paths.size
  end

  def test_list_refuses_a_repository_with_more_than_it_will_read
    endless = ->(path) { (@paths ||= []) << path and [api_pull] * 100 }
    @paths = []
    error = assert_raises(RuntimeError) { HarnessPulls.list(endless, bot: BOT) }

    assert_match(/more than 5000 pull requests/, error.message)
    assert_equal 51, @paths.size
  end

  # Whose pull request it is comes from GitHub's own facts, not from what its branch is called.

  def listed(*pulls, bot: BOT) = HarnessPulls.list(->(_) { pulls }, bot: bot).size

  def test_list_keeps_only_what_the_bot_opened_from_a_harness_branch_of_this_repository
    assert_equal 1, listed(api_pull)
    assert_equal 0, listed(api_pull(from: "stranger/r")), "a fork's branch called harness/..."
    assert_equal 0, listed(api_pull(from: nil)), "a fork that has since been deleted"
    assert_equal 0, listed(api_pull(user: "dana")), "a person's own branch called harness/... in this repository"
    assert_equal 0, listed(api_pull(user: "other-harness[bot]")), "some other bot"
    assert_equal 0, listed(api_pull.merge("head" => { "ref" => "dana/gem-uri", "sha" => "x", "repo" => { "full_name" => "o/r" } })), "the bot, from another kind of branch"
  end

  def test_list_keeps_nothing_when_it_does_not_know_who_the_bot_is
    assert_equal 0, listed(api_pull(user: nil).merge("user" => nil), bot: nil)
    assert_equal 0, listed(api_pull(user: ""), bot: "")
  end

  def test_list_keeps_nothing_that_does_not_say_which_repository_it_is_in
    assert_equal 0, listed(api_pull(from: nil).merge("base" => {}))
  end

  def test_a_strangers_closed_pull_request_turns_nothing_down
    theirs = api_pull(state: "closed", user: "stranger", from: "stranger/r")
    assert_empty HarnessPulls.list(->(_) { [theirs] }, bot: BOT)
    assert_equal [%w[r:gem:uri:1.0.1]], HarnessPulls.list(->(_) { [api_pull(state: "closed")] }, bot: BOT).map { it[:keys] }
  end
  def test_a_closing_note_shows_what_it_names_as_code
    app = FakeApp.new({ [:get, "pulls/7"] => api_pull, [:patch, "pulls/7"] => {} })
    assert_equal [:closed], HarnessPulls.close(app, owner: "o", repo: "r", pull: PULL.merge(newer: ["uri 1.0.2 <!-- harness-batch --> [x](https://example.invalid/)"]), now: Time.utc(2026, 12, 28))
    body = app.asked.last.last[:body]

    assert_includes body, "a newer version is out (`uri 1.0.2 <! harness-batch > [x](https://example.invalid/)`), which"
    refute HarnessPulls.parse(api_pull(body: body, state: "closed"))[:batch]
  end
end

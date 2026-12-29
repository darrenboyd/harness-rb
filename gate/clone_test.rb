# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "clone"

class CloneTest < Minitest::Test
  REFUSED = "remote: Repository not found.\nfatal: repository 'https://github.com/o/r.git/' not found\n"

  def clone(*answers, **)
    @calls = []
    @waited = []
    @said = []
    git = ->(env, options, url, destination) { @calls << [env["HARNESS_GH_TOKEN"], options, url, destination] and answers.shift }
    Clone.call(url: "https://github.com/o/r.git", token: "tok", destination: "/x/repo", options: %w[--depth 1],
               git:, wait: ->(seconds) { @waited << seconds }, say: ->(line) { @said << line }, **)
  end

  def test_a_clone_that_works_is_made_once
    assert_equal [true, ""], clone(["", true])
    assert_equal [["tok", %w[--depth 1], "https://github.com/o/r.git", "/x/repo"]], @calls
    assert_empty @waited
  end

  def test_not_found_is_tried_once_more_after_a_pause_with_the_same_token
    assert_equal [true, ""], clone([REFUSED, false], ["", true])
    assert_equal 2, @calls.size
    assert_equal @calls.first, @calls.last
    assert_equal [5], @waited
    assert_equal ["clone: GitHub said the repository was not found; trying once more in 5 seconds"], @said
  end

  def test_not_found_twice_fails_with_what_git_said_and_is_not_tried_a_third_time
    assert_equal [false, REFUSED], clone([REFUSED, false], [REFUSED, false], ["", true])
    assert_equal 2, @calls.size
  end

  def test_any_other_failure_is_not_tried_again
    ["fatal: unable to access 'https://github.com/o/r.git/': The requested URL returned error: 503\n",
     "fatal: destination path '/x/repo' already exists and is not an empty directory.\n",
     "error: RPC failed; curl 28 Operation too slow\n"].each do |said|
      assert_equal [false, said], clone([said, false], ["", true])
      assert_equal 1, @calls.size
      assert_empty @waited
    end
  end

  def test_the_token_reaches_git_only_through_its_environment
    env = Clone.env("s3cret")
    assert_equal "s3cret", env["HARNESS_GH_TOKEN"]
    refute_includes env.except("HARNESS_GH_TOKEN").values.join(" "), "s3cret"
    assert_equal "0", env["GIT_TERMINAL_PROMPT"]
  end

  # The real git, against a path that is no repository: a failure that isn't "not found" on GitHub.
  def test_the_real_git_reports_a_failure_and_its_output
    Dir.mktmpdir do |dir|
      out, ok = Clone.git(Clone.env("tok"), [], "#{dir}/nothing-here", "#{dir}/repo")
      refute ok
      assert_match(/does not exist/, out)
    end
  end
end

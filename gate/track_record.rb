# frozen_string_literal: true

require "base64"
require_relative "../playbooks/gems/main_moved"

# What became of the harness's pull requests after it opened them, read from GitHub by trusted
# code. Two questions: did a person have to change it before merging, and did it have to be undone
# afterwards.
module HarnessTrack
  MOST_PAGES = 10 # of 100 commits each

  module_function

  # Did a person change what a merged pull request does? Not "did they push to it": rebasing it or
  # merging main into it changes its commits and nothing it does. Returns true, false, or nil
  # when it can't be told.
  #
  #   get   asks for a path under the repo
  #   bot   the login the harness commits as
  def edited?(get, pull, bot:)
    return false if pull[:harness_head] == pull[:head]
    commits = get.("pulls/#{pull[:number]}/commits?per_page=100")
    return false if commits.any? && commits.all? { |c| [c.dig("author", "login"), c.dig("committer", "login")] == [bot, bot] }
    return nil unless pull[:harness_head]

    left, merged = [pull[:harness_head], pull[:head]].map { |sha| changes(get.("compare/#{pull[:base]}...#{sha}")) }
    left && merged && left != merged
  rescue GithubApp::Error => e
    raise unless e.status == 404 # a commit GitHub no longer has
  end

  # The lines a comparison adds and removes in each file, without where in the file they are. nil
  # when GitHub left some out, as it does for a very large change.
  def changes(comparison)
    files = comparison["files"] or return nil
    return nil if files.size >= MainMoved::MOST_FILES || files.any? { |f| f["patch"].nil? }
    files.to_h { |f| [f["filename"], f["patch"].lines.grep(/\A[+-]/).map(&:chomp).sort] }
  end

  # When a pull request was closed, did main already have every gem it moves, at that version or
  # a newer one? Then nobody turned it down. Asked of main as it was then: by now it may have
  # caught up some other way.
  def overtaken?(get, pull)
    return false if pull[:moved_to].empty?
    main = get.("commits?until=#{pull[:closed_at]}&per_page=1").first or return false
    has = MainMoved.parse(lockfile(get, ref: main.fetch("sha")))[:versions]
    pull[:moved_to].all? { |name, to| has[name] && MainMoved.reached?(has[name], [to]) }
  rescue ArgumentError # a version that isn't one
    false
  end

  # Messages of the commits on the default branch since a time, for `reverted_by`.
  def messages(get, since:)
    (1..MOST_PAGES).each_with_object([]) do |page, all|
      commits = get.("commits?since=#{since}&per_page=100&page=#{page}")
      all.concat(commits.map { |c| c.dig("commit", "message").to_s })
      break all if commits.size < 100
    end
  end

  # The first line of the commit that undid a pull request, if one did. Git and GitHub both say
  # which commit a revert undoes; GitHub also names the pull request.
  def reverted_by(pull, messages, repo:)
    commits = pull.values_at(:merge_commit, :head, :harness_head).compact
    messages.find do |message|
      message.scan(/^This reverts commit (\h{7,40})/).flatten.any? { |sha| commits.any? { |c| c.start_with?(sha) } } ||
        message.scan(/^Reverts (\S*)#(\d+)\b/).any? { |name, number| ["", repo].include?(name) && number.to_i == pull[:number] }
    end&.lines&.first&.strip
  end

  # The gems main now has at a lower version than a merged pull request gave them, as
  # "uri 1.1.2, after 1.1.3". A gem main no longer has wasn't moved back; it was dropped.
  def moved_back(pull, lockfile)
    has = MainMoved.parse(lockfile)[:versions]
    pull[:moved_to].filter_map do |name, to|
      "#{name} #{has[name].min}, after #{to}" if has[name] && !MainMoved.reached?(has[name], [to])
    rescue ArgumentError # a version that isn't one
      nil
    end
  end

  def lockfile(get, ref: nil) = Base64.decode64(get.("contents/Gemfile.lock#{"?ref=#{ref}" if ref}").fetch("content"))
end

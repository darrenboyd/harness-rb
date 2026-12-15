# frozen_string_literal: true

require "set"
require "rubygems"

# Could what main changed, since an open pull request was made, affect that pull request?
#
# Redoing the work in a container is the cautious answer and the expensive one. Most of what
# lands on main can't change what an upgrade does: another gem with nothing in common, a view, a
# test. Then it is enough to bring the branch up to date and let CI run on the result.
#
# This answers from plain data, read from GitHub by trusted code (control/pulls.rb). It names
# the reason when main's changes could matter and returns nil when they can't. Where it can't
# tell, it says they could.
module MainMoved
  SETTINGS = %w[Gemfile .harness.yml].freeze # what decides which gems may move, and how the work is checked
  LOCK = "Gemfile.lock"
  MOST_FILES = 300 # GitHub lists no more than this many changed files, so a list this long may be cut short

  module_function

  # main_files   the files main changed since the pull request's branch left it
  # pull_files   the files the pull request changes
  # moves        the gems the pull request moves
  # locks        a block giving [the lockfile where the branch left main, main's now, the branch's],
  #              asked for only when main changed the lockfile
  def reason(main_files:, pull_files:, moves:, &locks)
    return "main changed too many files to tell whether it matters" if main_files.size >= MOST_FILES
    if (changed = SETTINGS & main_files).any?
      return "main changed #{changed.join(" and ")}"
    end
    if (shared = (main_files & pull_files) - [LOCK]).any?
      return "main changed #{shared.first}, which it changes too"
    end
    return nil unless main_files.include?(LOCK)

    before, now, pull = locks.call.map { |text| parse(text) }
    moved = (before[:versions].keys | now[:versions].keys).reject { |name| before[:versions][name] == now[:versions][name] }.sort
    # Two gems have something in common when their dependency trees overlap: one needs the
    # other, or both need a third. Read from main's lockfile and the branch's together.
    needs = now[:needs].merge(pull[:needs]) { |_, a, b| a | b }
    moved.each do |theirs|
      moves.each do |ours|
        return "main moved #{theirs}, which it moves too" if theirs == ours
        return "main moved #{theirs}, which shares dependencies with #{ours}" if tree(theirs, needs).intersect?(tree(ours, needs))
      end
    end
    nil
  end

  # Does main already have everything a pull request proposes? Read from the lockfiles and not
  # from what the pull request says about itself: every gem its branch moved is on main at that
  # version or a newer one. Only for a pull request that changes the lockfile and nothing else;
  # one that also changes code proposes more than versions. Gives what main has, as
  # ["uri 1.1.3"], or nil when main doesn't have it all or it can't be told.
  def already_there(pull_files:, &locks)
    return nil unless pull_files == [LOCK]

    before, now, pull = locks.call.map { |text| parse(text) }
    moved = (before[:versions].keys | pull[:versions].keys).reject { |name| before[:versions][name] == pull[:versions][name] }.sort
    return nil unless moved.any? && moved.all? { |name| reached?(now[:versions][name], pull[:versions][name]) }
    moved.filter_map { |name| "#{name} #{now[:versions][name].map { |v| plain(v) }.min}" if now[:versions].key?(name) }
  rescue ArgumentError # a version that isn't one
    nil
  end

  # Is main's version of a gem at least the pull request's? A gem the pull request drops has
  # to be gone from main too.
  def reached?(mains, pulls)
    mains, pulls = mains.to_a, pulls.to_a
    return mains.empty? if pulls.empty?
    mains.any? && mains.map { |v| plain(v) }.min >= pulls.map { |v| plain(v) }.max
  end

  # "1.7.1-x86_64-linux" is version 1.7.1, locked for one platform.
  def plain(version) = Gem::Version.new(version[/\A[^-]+/])

  # A lockfile's gems: the versions of each (one for each platform it is locked for), and what
  # each needs. Under "specs:" a gem is indented four spaces and what it needs six.
  def parse(text)
    versions, needs, gem = Hash.new { |h, k| h[k] = Set.new }, Hash.new { |h, k| h[k] = Set.new }, nil
    text.to_s.each_line do |line|
      if (m = line.match(/\A {4}(\S+) \((.+)\)\s*\z/)) then versions[gem = m[1]] << m[2]
      elsif (m = line.match(/\A {6}(\S+)/)) then needs[gem] << m[1] if gem
      elsif line !~ /\A\s/ then gem = nil
      end
    end
    [versions, needs].each { |h| h.default_proc = nil } # a gem that isn't there reads as nil, and isn't added by asking
    { versions: versions, needs: needs }
  end

  # A gem and everything it needs, all the way down.
  def tree(name, needs, seen = Set.new)
    return seen unless seen.add?(name)
    (needs[name] || []).each { |n| tree(n, needs, seen) }
    seen
  end
end

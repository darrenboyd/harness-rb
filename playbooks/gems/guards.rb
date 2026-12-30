# frozen_string_literal: true

require "bundler"
require_relative "tier"

# Guards: rules a proposed gem upgrade has to satisfy, checked on the trusted side from the diff
# the container left. The checks (rspec and the rest) say the app still works. The guards say the
# change is the one that was asked for, and nothing else.
#
# Nothing here trusts what the container said it did, and nothing here parses text the container
# wrote. The inputs are the change as this side's own git read it from a clean copy (see
# gate/read_change.rb: the files, the Gemfile's and lockfile's diff, the lockfile as it ends up),
# and the plan the harness made before the container started.
module Guards
  # Paths a change may touch. With no model there is nothing to edit but the lockfile. An agent
  # repairing a failed upgrade may also change the app, but never the specs, CI or the tooling,
  # and never .harness.yml: the file that says what the checks are can't be changed by a run.
  ALLOWED = {
    attempt: [%r{\AGemfile\.lock\z}],
    hold: [%r{\AGemfile(\.lock)?\z}], # lifting a version hold also edits the Gemfile
    agent: [%r{\AGemfile(\.lock)?\z}, %r{\A(app|lib|config)/}]
  }.freeze
  LINKS = %w[120000 160000].freeze # a symbolic link, a submodule
  NEVER = [%r{\Aspec/}, %r{\Atest/}, %r{\A\.github/}, %r{\Aconfig/ci\.rb\z}, %r{\Abin/}, %r{\A\.rubocop}, %r{\A\.harness\.yml\z}].freeze

  # Lines a version bump may change in a lockfile: a resolved gem, one of its dependencies, or a
  # checksum. Anything else (a source URL, a git remote, the platforms) is not a version bump.
  # How big a step is, smallest first. A step the plan didn't name is bigger than any of them.
  STEPS = %w[patch minor major].freeze
  LOCK_LINE = /\A[-+](?: {4}\S+ \(\S+\)| {6}\S+(?: \(.+\))?| {2}\S+ \(\S+\) sha256=\h+)\s*\z/

  module_function

  # sensitive: the project's own list of gems that are only ever reported, as the trusted side
  # read it from main for this run. nil means it wasn't read, and then nothing passes.
  def check(change:, plan:, sensitive:, mode: :attempt)
    report_only = Tier::RAILS + sensitive.to_a
    applies = change["applies"] == true
    listed = applies ? change.fetch("files") : []
    files = listed.map { |f| f["path"] }
    diff = applies ? change.fetch("diff") : ""
    lock_after = change["lock_after"]
    lock_diff = diff[%r{^diff --git a/Gemfile\.lock b/Gemfile\.lock\n.*?(?=^diff --git |\z)}m].to_s
    moves = lockfile_moves(lock_diff, plan, lock_after)
    tier = plan["tier"]
    raised = []
    # A gem nobody planned to move, required by one that was. The tier rules send a minor step
    # in a runtime gem to a person, and the gate doesn't know which gems are runtime, so any
    # required gem that moves by more than a patch is read by a person.
    bigger = moves.select { |m| m[:why] == "forced" && m[:distance] && m[:distance] != "patch" }
    if bigger.any? && tier < 2
      tier = 2
      raised << "a required gem moved by more than a patch (#{bigger.map { |m| "#{m[:name]} #{m[:from]} -> #{m[:to]}" }.join(", ")})"
    end
    if moves.any? { |m| m[:why] == "dependent" } && tier < 2
      tier = 2
      raised << "a gem that depends on a planned one had to move too"
    end
    # An agent changing the application has made a judgment about what the owner meant. However
    # small the gem's move, a person reads that.
    app_files = files.grep(%r{\A(app|lib|config)/})
    if mode == :agent && app_files.any? && tier < 2
      tier = 2
      raised << "an agent changed application code (#{app_files.join(", ")})"
    end
    gemfile_diff = diff[%r{^diff --git a/Gemfile b/Gemfile\n.*?(?=^diff --git |\z)}m].to_s
    planned_line = Regexp.union(plan["gems"].map { |g| /gem\s+["']#{Regexp.escape(g["name"])}["']/ })

    results = [
      guard("the diff applies to a clean copy of main", applies ? [] : [change["error"].to_s]) { |bad| bad.first },
      guard("no file is a link or a submodule", listed.select { |f| LINKS.include?(f["mode"]) }) { |bad| "links: #{bad.map { |f| f["path"] }.join(", ")}" },
      guard("only allowed files changed", files.reject { |f| ALLOWED.fetch(mode).any? { |ok| f.match?(ok) } }) { |bad| "not allowed: #{bad.join(", ")}" },
      guard("no spec, CI or tooling file changed", files.select { |f| NEVER.any? { |no| f.match?(no) } }) { |bad| "changed: #{bad.join(", ")}" },
      guard("the lockfile changed only gem versions", lock_diff.lines.grep(/\A[-+](?![-+])/).reject { |l| l.match?(LOCK_LINE) }) { |bad| "other lines changed: #{bad.first(3).map(&:strip).join(" | ")}" },
      guard("the Gemfile changed only the planned gems' lines", gemfile_diff.lines.grep(/\A[-+](?![-+])/).reject { |l| l.match?(planned_line) || l.match?(/\A[-+]\s*(#.*)?\z/) }) { |bad| "other lines changed: #{bad.first(3).map(&:strip).join(" | ")}" },
      # The detector's target is the most a gem may move. Bundler may settle on less.
      guard("every planned gem moved forward, and no further than its target", plan["gems"].reject { |g| moves.any? { |m| m[:name] == g["name"] && m[:to] && Gem::Version.new(m[:to]) > Gem::Version.new(g["installed"]) && Gem::Version.new(m[:to]) <= Gem::Version.new(g["target"]) } }) { |bad| "not within range: #{bad.map { |g| g["name"] }.join(", ")}" },
      guard("every gem is locked at one version, on every platform", moves.select { |m| m[:mixed] }) { |bad| "more than one version: #{bad.map { |m| m[:name] }.join(", ")}" },
      guard("only gems that moved have other lines changed", stray_lines(lock_diff, moves)) { |bad| "changed without moving: #{bad.first(3).join(" | ")}" },
      guard("every other gem that moved is tied to a planned one", moves.select { |m| m[:why] == "unexplained" }) { |bad| "unexplained: #{bad.map { |m| "#{m[:name]} #{m[:from]} -> #{m[:to]}" }.join(", ")}" },
      # The tier rules keep Rails and the project's sensitive gems out of every plan. A planned
      # gem can still require one of them to move, and bundler will oblige. Whatever the reason,
      # a gem that is only reported doesn't move in a proposal.
      guard("no gem that is only reported moved", sensitive.nil? ? ["the project's sensitive list was not read"] : moves.select { |m| report_only.include?(m[:name]) }.map { |m| "#{m[:name]} #{m[:from] || "(new)"} -> #{m[:to] || "(removed)"}" }) { |bad| bad.join(", ") },
      guard("no gem went backwards", moves.select { |m| m[:from] && m[:to] && Gem::Version.new(m[:to]) < Gem::Version.new(m[:from]) }) { |bad| "downgraded: #{bad.map { |m| m[:name] }.join(", ")}" },
      # The tier came from the size of step the worker reported. Here the size is read from the
      # lockfile itself: a gem let through at a low tier as a patch must have moved by a patch.
      guard("no gem at a low tier took a bigger step than the plan named", bigger_steps(plan, moves)) { |bad| "bigger than planned: #{bad.join(", ")}" },
      guard("a batch holds only routine gems", plan["batch"] ? plan["gems"].reject { |g| g["tier"].is_a?(Integer) && g["tier"] <= 1 } : []) { |bad| "not routine: #{bad.map { |g| g["name"] }.join(", ")}" }
    ]
    { passed: results.all? { |r| r[:passed] }, tier: tier, tier_raised_because: raised, files: files, moves: moves, guards: results }
  end

  # Planned gems below tier 2 whose move in the lockfile is a bigger step than the plan named for
  # them, or whose planned step isn't one of the three known sizes. A gem that didn't move at all
  # is another guard's business.
  def bigger_steps(plan, moves)
    plan["gems"].select { |g| (g["tier"] || plan["tier"]) < 2 }.filter_map do |g|
      move = moves.find { |m| m[:name] == g["name"] && m[:from] && m[:to] } or next
      allowed, took = STEPS.index(g["distance"]), STEPS.index(move[:distance])
      "#{g["name"]} #{move[:from]} -> #{move[:to]} is #{move[:distance]}, planned as #{g["distance"].inspect}" unless allowed && took <= allowed
    end
  end

  def guard(name, offenders)
    { guard: name, passed: offenders.empty?, detail: offenders.empty? ? nil : yield(offenders) }
  end

  # Every gem whose version changed, and why: it was planned; or a planned gem's new version
  # requires it ("forced", found by walking the new lockfile down from the planned gems); or it
  # depends on a planned gem and had to move to stay compatible ("dependent", found by walking up);
  # or nothing explains it.
  def lockfile_moves(lock_diff, plan, lock_after)
    removed, added = Hash.new { |h, k| h[k] = [] }, Hash.new { |h, k| h[k] = [] }
    lock_diff.each_line do |line|
      next unless (m = line.match(/\A([-+]) {4}(\S+) \((\S+)\)\s*\z/))
      # A gem with compiled code is locked once per platform, as "pg (1.7.1-x86_64-linux)".
      # The version is the part before the platform. Every platform's line is kept: the gem is
      # judged by the furthest any of them went.
      (m[1] == "-" ? removed : added)[m[2]] |= [m[3][/\A[^-]+/]]
    end
    furthest = ->(versions) { versions.max_by { |v| Gem::Version.new(v) } }
    planned = plan["gems"].map { |g| g["name"] }
    reachable = reachable_from(planned, lock_after)
    dependents = dependents_of(planned, lock_after)
    (removed.keys | added.keys).sort.map do |name|
      from, to = furthest.(removed[name]), furthest.(added[name])
      why = if planned.include?(name) then "planned"
      elsif to && reachable.include?(name) then "forced"
      elsif to && dependents.include?(name) then "dependent"
      else "unexplained"
      end
      { name: name, from: from, to: to, why: why, distance: from && to ? distance(from, to) : nil,
        mixed: removed[name].size > 1 || added[name].size > 1 }.reject { |key, value| key == :mixed && !value }
    end
  end

  # Changed lines that belong to a gem whose version didn't change: one of its requirements, or
  # its checksum. A gem at the same version requires what it always did and has the checksum it
  # always had, so such a line is not part of any upgrade. The diff carries the whole lockfile
  # as context, so every requirement line sits under its gem's own line.
  def stray_lines(lock_diff, moves)
    moved = moves.map { |m| m[:name] }
    under = nil
    lock_diff.each_line.filter_map do |line|
      if (m = line.match(/\A[-+ ] {4}(\S+) \(\S+\)\s*\z/)) then under = m[1]
      elsif line.match?(/\A[-+ ] {0,3}\S/) then under = nil # a section heading: no gem above
      end
      next unless line.match?(/\A[-+](?![-+])/)

      if (m = line.match(/\A[-+] {2}(\S+) \(\S+\) sha256=/)) then line.strip unless moved.include?(m[1])
      elsif line.match?(/\A[-+] {6}\S/) then line.strip unless under && moved.include?(under)
      end
    end
  end

  def reachable_from(names, lock_after)
    return [] unless lock_after
    specs = Bundler::LockfileParser.new(lock_after).specs.to_h { |s| [s.name, s] }
    seen = {}
    queue = names.dup
    until queue.empty?
      name = queue.shift
      next if seen[name] || !specs[name]
      seen[name] = true
      queue.concat(specs[name].dependencies.map(&:name))
    end
    seen.keys - names
  end

  # Gems whose own dependencies, followed all the way down, include one of the named gems.
  def dependents_of(names, lock_after)
    return [] unless lock_after
    specs = Bundler::LockfileParser.new(lock_after).specs.to_h { |s| [s.name, s] }
    specs.keys.select { |name| !names.include?(name) && (reachable_from([name], lock_after) & names).any? }
  end

  def distance(from, to)
    a, b = [from, to].map { |v| Gem::Version.new(v).segments.first(3) + [0, 0] }
    return "major" if a[0] != b[0]
    return "minor" if a[1] != b[1]
    "patch"
  end
end

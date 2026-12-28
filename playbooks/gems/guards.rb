# frozen_string_literal: true

require "bundler"

# Guards: rules a proposed gem upgrade has to satisfy, checked on the trusted side from the diff
# the container left. The checks (rspec and the rest) say the app still works. The guards say the
# change is the one that was asked for, and nothing else.
#
# Nothing here trusts what the container said it did. The inputs are the diff, the lockfile as it
# ended up, and the plan the harness made before the container started.
module Guards
  # Paths a change may touch. With no model there is nothing to edit but the lockfile. An agent
  # repairing a failed upgrade may also change the app, but never the specs, CI or the tooling,
  # and never .harness.yml: the file that says what the checks are can't be changed by a run.
  ALLOWED = {
    attempt: [%r{\AGemfile\.lock\z}],
    hold: [%r{\AGemfile(\.lock)?\z}], # lifting a version hold also edits the Gemfile
    agent: [%r{\AGemfile(\.lock)?\z}, %r{\A(app|lib|config)/}]
  }.freeze
  NEVER = [%r{\Aspec/}, %r{\Atest/}, %r{\A\.github/}, %r{\Aconfig/ci\.rb\z}, %r{\Abin/}, %r{\A\.rubocop}, %r{\A\.harness\.yml\z}].freeze

  # Lines a version bump may change in a lockfile: a resolved gem, one of its dependencies, or a
  # checksum. Anything else (a source URL, a git remote, the platforms) is not a version bump.
  # How big a step is, smallest first. A step the plan didn't name is bigger than any of them.
  STEPS = %w[patch minor major].freeze
  LOCK_LINE = /\A[-+](?: {4}\S+ \(\S+\)| {6}\S+(?: \(.+\))?| {2}\S+ \(\S+\) sha256=\h+)\s*\z/

  module_function

  def check(diff:, plan:, lock_after:, mode: :attempt)
    files = diff.scan(%r{^diff --git a/(\S+) b/(\S+)$}).flatten.uniq
    lock_diff = diff[%r{^diff --git a/Gemfile\.lock b/Gemfile\.lock\n.*?(?=^diff --git |\z)}m].to_s
    moves = lockfile_moves(lock_diff, plan, lock_after)
    tier = plan["tier"]
    raised = []
    if moves.any? { |m| m[:why] == "forced" && m[:distance] == "major" } && tier < 2
      tier = 2
      raised << "a forced gem moved a major version"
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
      guard("only allowed files changed", files.reject { |f| ALLOWED.fetch(mode).any? { |ok| f.match?(ok) } }) { |bad| "not allowed: #{bad.join(", ")}" },
      guard("no spec, CI or tooling file changed", files.select { |f| NEVER.any? { |no| f.match?(no) } }) { |bad| "changed: #{bad.join(", ")}" },
      guard("the lockfile changed only gem versions", lock_diff.lines.grep(/\A[-+](?![-+])/).reject { |l| l.match?(LOCK_LINE) }) { |bad| "other lines changed: #{bad.first(3).map(&:strip).join(" | ")}" },
      guard("the Gemfile changed only the planned gems' lines", gemfile_diff.lines.grep(/\A[-+](?![-+])/).reject { |l| l.match?(planned_line) || l.match?(/\A[-+]\s*(#.*)?\z/) }) { |bad| "other lines changed: #{bad.first(3).map(&:strip).join(" | ")}" },
      # The detector's target is the most a gem may move. Bundler may settle on less.
      guard("every planned gem moved forward, and no further than its target", plan["gems"].reject { |g| moves.any? { |m| m[:name] == g["name"] && m[:to] && Gem::Version.new(m[:to]) > Gem::Version.new(g["installed"]) && Gem::Version.new(m[:to]) <= Gem::Version.new(g["target"]) } }) { |bad| "not within range: #{bad.map { |g| g["name"] }.join(", ")}" },
      guard("every other gem that moved is tied to a planned one", moves.select { |m| m[:why] == "unexplained" }) { |bad| "unexplained: #{bad.map { |m| "#{m[:name]} #{m[:from]} -> #{m[:to]}" }.join(", ")}" },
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
    removed, added = {}, {}
    lock_diff.each_line do |line|
      next unless (m = line.match(/\A([-+]) {4}(\S+) \((\S+)\)\s*\z/))
      # A gem with compiled code is locked once per platform, as "pg (1.7.1-x86_64-linux)".
      # The version is the part before the platform.
      (m[1] == "-" ? removed : added)[m[2]] = m[3][/\A[^-]+/]
    end
    planned = plan["gems"].map { |g| g["name"] }
    reachable = reachable_from(planned, lock_after)
    dependents = dependents_of(planned, lock_after)
    (removed.keys | added.keys).sort.map do |name|
      from, to = removed[name], added[name]
      why = if planned.include?(name) then "planned"
      elsif to && reachable.include?(name) then "forced"
      elsif to && dependents.include?(name) then "dependent"
      else "unexplained"
      end
      { name: name, from: from, to: to, why: why, distance: from && to ? distance(from, to) : nil }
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

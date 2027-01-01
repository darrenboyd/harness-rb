# frozen_string_literal: true

# The detector for the gem-upgrade job. No model is involved: this is plain code that turns "what
# could move?" and "what must move?" into a list of candidates, each with the facts needed to
# decide what to do about it.
#
# It runs inside a worker container, in a copy of the app, because a Gemfile is Ruby code and
# reading it means running it. It prints JSON and changes nothing.

require "bundler"
require "json"
require "net/http"
require "open3"
require "time"

definition = Bundler.definition
direct = definition.dependencies.to_h { |d| [d.name, d] }
cooldown_days = File.read("Gemfile")[/cooldown:\s*(\d+)/, 1].to_i

# Which groups load each gem, including gems the Gemfile doesn't name. A transitive gem belongs to
# the groups of every direct gem that leads to it: rubocop-ast is development and test only because
# only rubocop needs it, while rack is runtime because rails does.
locked = definition.locked_gems.specs.to_h { |s| [s.name, s] }
groups_of = Hash.new { |h, k| h[k] = [] }
direct.each_value do |dep|
  queue = [dep.name]
  seen = {}
  until queue.empty?
    name = queue.shift
    next if seen[name] || !locked[name]
    seen[name] = true
    groups_of[name] |= dep.groups.map(&:to_s)
    queue.concat(locked[name].dependencies.map(&:name))
  end
end

# What must move: gems in the lockfile with a known advisory. The advisory database was put in
# place by trusted code; this container can't fetch it.
# (It is its own program, installed outside the app's bundle, so it runs with Bundler's
# environment cleared.)
audit_out, = Bundler.with_unbundled_env { Open3.capture2("bundle-audit", "check", "--format", "json") }
advisories = Hash.new { |h, k| h[k] = [] }
JSON.parse(audit_out).fetch("results", []).each do |result|
  next unless result["type"] == "unpatched_gem"
  a = result.fetch("advisory")
  advisories[result.dig("gem", "name")] << {
    id: a["ghsa"] ? "GHSA-#{a["ghsa"]}" : a["id"], criticality: a["criticality"], title: a["title"],
    patched: Array(a["patched_versions"])
  }
end

# What is behind: `bundle outdated`, one gem per line. That is every gem with a newer release,
# whether or not anything can be done about it.
#
# A listing that failed must not read as "nothing is behind". Bundler exits 0 when nothing is
# listed and 1 when something is; any other exit, or a 1 that lists no gem, is a failure (the
# registry couldn't be read, say), and detection stops there.
listed = lambda do |*options|
  out, status = Open3.capture2e("bundle", "outdated", "--parseable", *options)
  found = out.scan(/^(\S+) \(newest (\S+?), installed (\S+?)[,)]/)
  unless status.exitstatus == 0 || (status.exitstatus == 1 && found.any?)
    abort "`bundle outdated #{options.join(" ")}` failed (exit #{status.exitstatus}), so what is behind isn't known:\n#{out.lines.last(5).join}"
  end
  found.to_h { |name, newest, installed| [name, [newest, installed]] }
end
outdated = listed.()
# What can move, and to which version: the same question put to bundler's resolver (--strict),
# which applies the Gemfile's requirements, every other gem's dependencies and the cooldown.
# A gem that is behind and not in this list is held by one of those.
reachable = listed.("--strict").transform_values { |version, _| Gem::Version.new(version) }
advisories.each_key { |name| outdated[name] ||= [nil, definition.locked_gems.specs.find { |s| s.name == name }.version.to_s] }

# Every released version of a gem, with its release time, from the RubyGems API. A worker
# container reaches the registry only through the proxy's read-only door (HARNESS_REGISTRY).
def releases(name)
  uri = URI("#{ENV.fetch("HARNESS_REGISTRY", "https://rubygems.org")}/api/v1/versions/#{name}.json")
  http = Net::HTTP.new(uri.host, uri.port, nil) # nil: straight there, not through HTTPS_PROXY
  http.use_ssl = uri.scheme == "https"
  JSON.parse(http.get(uri.path).body).reject { |v| v["prerelease"] || v["yanked"] }
      .map { |v| [Gem::Version.new(v["number"]), Time.parse(v["created_at"])] }
end

def distance(from, to)
  a, b = [from, to].map { |v| v.segments.first(3) + [0, 0] }
  return "major" if a[0] != b[0]
  return "minor" if a[1] != b[1]
  "patch"
end

now = Time.now
candidates = outdated.sort.map do |name, (newest, installed_s)|
  installed = Gem::Version.new(installed_s)
  dep = direct[name]
  newer = releases(name).select { |version, _| version > installed }.sort_by(&:first)
  allowed = dep ? newer.select { |version, _| dep.requirement.satisfied_by?(version) } : newer
  aged = allowed.select { |_, at| now - at >= cooldown_days * 86_400 }

  # A fix for an advisory must satisfy one "patched" rule of every advisory against the gem.
  fixes = lambda do |list|
    list.select { |version, _| advisories[name].all? { |a| a[:patched].any? { |p| Gem::Requirement.new(*p.split(/,\s*/)).satisfied_by?(version) } } }
  end

  target, released, bypass =
    if advisories.key?(name)
      # Security: the newest fixed version outside the cooldown; failing that, the oldest fixed
      # version inside it, since a known hole outweighs the risk of a fresh release.
      if (pick = fixes.(aged).last) then [*pick, false]
      elsif (pick = fixes.(allowed).first) then [*pick, true]
      end
    elsif (version = reachable[name]) then [version, newer.to_h[version], false]
    end
  # What holds a gem that the Gemfile and the cooldown would both let move: another gem in the
  # lockfile whose own requirement stops short of the newest release.
  pinned_by = locked.values.select { |spec| aged.any? && spec.dependencies.any? { |d| d.name == name && !d.requirement.satisfied_by?(aged.last.first) } }
                    .map { |spec| "#{spec.name} (#{spec.dependencies.find { |d| d.name == name }.requirement})" }

  {
    key: target && "gem:#{name}:#{target}", # the trusted side puts the project in front (playbooks/gems/add-tiers)
    name: name, installed: installed.to_s, newest: newest || newer.last&.first&.to_s, target: target&.to_s,
    distance: target && distance(installed, target),
    direct: !dep.nil?, groups: groups_of[name].sort, requirement: dep && dep.requirement.to_s,
    target_released: released&.utc&.strftime("%Y-%m-%d"), target_age_days: released && ((now - released) / 86_400).floor,
    held_by: if target then nil
             elsif allowed.empty? && newer.any? then "the Gemfile requirement #{dep.requirement}"
             elsif aged.empty? && allowed.any? then "the #{cooldown_days}-day cooldown"
             elsif pinned_by.any? then "what #{pinned_by.join(" and ")} will accept"
             elsif newer.any? then "bundler's resolver, which won't move it"
             end,
    cooldown_bypass: bypass || false,
    advisories: advisories.fetch(name, []).map { |a| a.slice(:id, :criticality, :title) }
  }
end

puts JSON.pretty_generate(detected_at: now.utc.iso8601, cooldown_days: cooldown_days, candidates: candidates)

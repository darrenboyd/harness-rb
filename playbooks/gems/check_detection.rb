# frozen_string_literal: true

require "bundler"
require "date"
require "json"
require "net/http"
require "time"
require "yaml"
require_relative "../../gate/plain"

# What the detector found, checked on the trusted side before anything is decided from it.
#
# The detector runs in a worker container, because reading a Gemfile means running it. So its
# findings are a container's word. Everything that trusted code can find out for itself, it
# does, here, and the detector's version of it is thrown away or must agree:
#
#   - which gems are installed, at which version: the lockfile, from the trusted clone
#   - the cooldown: the Gemfile's text, from the same clone
#   - which gems have a known advisory, and what fixes it: the advisory database
#   - that a target is a real release, and when it was released: rubygems.org
#   - the size of the step, the key, and the time of detection: computed here
#
# A detection that disagrees with any of these is refused whole, and loudly. A detector that
# is wrong about one thing isn't believed about the rest.
#
# What is still the detector's word, because only running the Gemfile can say: which groups
# load a gem, what the Gemfile requires, and which version bundler's resolver would accept. The
# most a wrong answer there can do is described in README.md.
module CheckDetection
  Refused = Class.new(StandardError)
  DAY = 86_400

  module_function

  # detection:  what the detector printed, parsed
  # lock, gemfile: the text of the project's Gemfile.lock and Gemfile, from the trusted clone
  # advisories: ->(name, version) the known advisories against that version (see advisory_db)
  # releases:   ->(name) { "1.2.3" => the time it was released } (see rubygems)
  def call(detection, lock:, gemfile:, advisories:, releases:, now: Time.now)
    locked = Hash.new { |hash, name| hash[name] = [] }
    Bundler::LockfileParser.new(lock).specs.each { |spec| locked[spec.name] << spec.version }
    cooldown = gemfile[/cooldown:\s*(\d+)/, 1].to_i
    holes = locked.to_h { |name, versions| [name, versions.flat_map { |v| advisories.(name, v) }.uniq { |a| a[:id] }] }.reject { |_, list| list.empty? }

    list = detection.is_a?(Hash) && detection["candidates"]
    refuse "it isn't a list of candidates" unless list.is_a?(Array) && list.all?(Hash)
    names = list.map { |c| c["name"] }
    refuse "it names a gem twice" unless names.uniq.size == names.size
    left_out = holes.keys - names
    refuse "it leaves out #{left_out.join(", ")}, which the advisory database has an advisory against" if left_out.any?

    { "detected_at" => now.utc.iso8601, "cooldown_days" => cooldown,
      "candidates" => list.map { |c| candidate(c, locked, holes, cooldown, releases, now) } }
  end

  def candidate(found, locked, holes, cooldown, releases, now)
    name = found["name"]
    refuse "#{name.inspect[0, 40]} is not a gem in the lockfile" unless Plain.word?(name) && locked.key?(name)
    installed = version(found["installed"], "#{name}'s installed version")
    refuse "#{name} is not locked at #{installed}" unless locked[name].include?(installed)
    target = found["target"] && version(found["target"], "#{name}'s target")
    refuse "#{name}'s target #{target} is not newer than #{installed}" if target && target <= installed
    known = holes.fetch(name, [])

    if target
      released = releases.(name)[target.to_s] or refuse "#{name} #{target} is not a release rubygems.org lists"
      age = ((now - released) / DAY).floor
      unfixed = known.reject { |a| a[:patched].any? { |rule| rule.satisfied_by?(target) } }
      refuse "#{name} #{target} doesn't fix #{unfixed.map { |a| a[:id] }.join(", ")}" if unfixed.any?
      # Only a fix for a known advisory may be younger than the cooldown.
      young = now - released < cooldown * DAY
      refuse "#{name} #{target} was released #{age} days ago, inside the #{cooldown}-day cooldown, and fixes no advisory" if young && known.empty?
    end
    groups = found["groups"]
    refuse "#{name}'s groups aren't a list of names" unless groups.is_a?(Array) && groups.all? { |group| Plain.word?(group) }
    newest = found["newest"] && version(found["newest"], "#{name}'s newest version")

    { "key" => target && "gem:#{name}:#{target}", # add-tiers puts the project in front
      "name" => name, "installed" => installed.to_s, "newest" => newest&.to_s, "target" => target&.to_s,
      "distance" => target && distance(installed, target),
      "direct" => found["direct"] == true, "groups" => groups.sort, "requirement" => words(found["requirement"]),
      "target_released" => released&.utc&.strftime("%Y-%m-%d"), "target_age_days" => age,
      "held_by" => target ? nil : words(found["held_by"]),
      "cooldown_bypass" => young || false,
      "advisories" => known.map { |a| { "id" => a[:id], "criticality" => a[:criticality], "title" => a[:title] } } }
  end

  def distance(from, to)
    a, b = [from, to].map { |v| v.segments.first(3) + [0, 0] }
    return "major" if a[0] != b[0]
    return "minor" if a[1] != b[1]

    "patch"
  end

  def version(text, what)
    refuse "#{what} (#{text.inspect[0, 40]}) is not a version" unless Plain.word?(text) && Gem::Version.correct?(text)
    Gem::Version.new(text)
  end

  # A reason or a requirement in the detector's own words: kept as one short line of text.
  def words(text)
    return nil if text.nil?
    refuse "a reason isn't text" unless text.is_a?(String)

    Plain.shorten(Plain.scrub(text).gsub(/\s+/, " ").strip, 200)
  end

  def refuse(why) = raise(Refused, why)

  # The advisory database (rubysec/ruby-advisory-db), as trusted code cloned it: one YAML file
  # for each advisory, under gems/<name>/. A version is affected unless one of the advisory's
  # "patched" or "unaffected" rules covers it.
  def advisory_db(dir)
    lambda do |name, version|
      Dir[File.join(dir, "gems", name, "*.yml")].sort.filter_map do |file|
        a = YAML.safe_load_file(file, permitted_classes: [Date, Time])
        rules = ->(field) { Array(a[field]).map { |rule| Gem::Requirement.new(*rule.to_s.split(/,\s*/)) } }
        patched = rules.("patched_versions")
        next if (patched + rules.("unaffected_versions")).any? { |rule| rule.satisfied_by?(version) }

        id = a["ghsa"] ? "GHSA-#{a["ghsa"]}" : a["cve"] ? "CVE-#{a["cve"]}" : a["osvdb"] ? "OSVDB-#{a["osvdb"]}" : File.basename(file, ".yml")
        { id: id, criticality: criticality(a), title: a["title"].to_s, patched: patched }
      end
    end
  end

  def criticality(advisory)
    if (score = advisory["cvss_v3"])
      score.to_f.zero? ? "none" : score.to_f < 4 ? "low" : score.to_f < 7 ? "medium" : score.to_f < 9 ? "high" : "critical"
    elsif (score = advisory["cvss_v2"])
      score.to_f < 4 ? "low" : score.to_f < 7 ? "medium" : "high"
    end
  end

  # Every release of a gem that can be installed, with its release time, as rubygems.org gives it.
  def rubygems(get: method(:fetch))
    seen = {}
    lambda do |name|
      seen[name] ||= JSON.parse(get.("https://rubygems.org/api/v1/versions/#{name}.json"))
                         .reject { |v| v["prerelease"] || v["yanked"] }.to_h { |v| [v["number"], Time.parse(v["created_at"])] }
    end
  end

  def fetch(url)
    uri = URI(url)
    res = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) { |http| http.get(uri.request_uri, "User-Agent" => "harness") }
    res.is_a?(Net::HTTPSuccess) ? res.body : refuse("rubygems.org answered #{res.code} for #{uri.path}")
  end
end

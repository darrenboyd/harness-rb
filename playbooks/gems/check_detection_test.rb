# frozen_string_literal: true

#   ruby playbooks/gems/check_detection_test.rb

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "check_detection"

# The detector's findings are a container's word. Each test is one thing it might say.
class CheckDetectionTest < Minitest::Test
  NOW = Time.utc(2026, 12, 30, 12)
  LOCK = <<~LOCK
    GEM
      remote: https://rubygems.org/
      specs:
        nokogiri (1.18.8-x86_64-linux-gnu)
        nokogiri (1.18.8-arm64-darwin)
        puma (8.1.2)
        rack (3.2.9)
        rubocop (1.93.0)
        uri (1.1.3)

    PLATFORMS
      ruby

    DEPENDENCIES
      puma
  LOCK
  GEMFILE = "source \"https://rubygems.org\", cooldown: 7\n"
  RELEASED = { "puma" => { "8.1.3" => 20, "8.2.0" => 2 }, "rack" => { "3.2.10" => 1, "3.2.11" => 0 }, "rubocop" => { "1.94.0" => 30 }, "uri" => { "1.1.4" => 9 }, "nokogiri" => { "1.18.9" => 40 } }.freeze
  RACK_HOLE = { id: "GHSA-rack", criticality: "high", title: "Denial of service", patched: [Gem::Requirement.new(">= 3.2.10")] }.freeze

  def found(name, installed, target, **more)
    { "key" => target && "gem:#{name}:#{target}", "name" => name, "installed" => installed, "newest" => target, "target" => target, "distance" => "patch", "direct" => true,
      "groups" => %w[default], "requirement" => ">= 0", "target_released" => "2026-01-01", "target_age_days" => 999, "held_by" => nil, "cooldown_bypass" => false, "advisories" => [] }.merge(more.transform_keys(&:to_s))
  end

  PUMA = ["puma", "8.1.2", "8.1.3"].freeze

  def check(*candidates, holes: {}, lock: LOCK, gemfile: GEMFILE, detection: nil)
    advisories = ->(name, version) { holes.fetch(name, []).reject { |a| a[:patched].any? { |rule| rule.satisfied_by?(version) } } }
    releases = ->(name) { RELEASED.fetch(name, {}).transform_values { |days| NOW - days * 86_400 } }
    CheckDetection.call(detection || { "detected_at" => "whenever", "cooldown_days" => 0, "candidates" => candidates }, lock:, gemfile:, advisories:, releases:, now: NOW)
  end

  def refusal(...) = assert_raises(CheckDetection::Refused) { check(...) }.message

  def test_an_honest_detection_passes_with_what_can_be_known_written_by_trusted_code
    checked = check(found(*PUMA), found("uri", "1.1.3", nil, "held_by" => "the 7-day cooldown", "newest" => "1.1.5"))

    assert_equal ["2026-12-30T12:00:00Z", 7], checked.values_at("detected_at", "cooldown_days")
    puma, uri = checked["candidates"]
    assert_equal({ "key" => "gem:puma:8.1.3", "name" => "puma", "installed" => "8.1.2", "newest" => "8.1.3", "target" => "8.1.3", "distance" => "patch", "direct" => true,
                   "groups" => %w[default], "requirement" => ">= 0", "target_released" => "2026-12-10", "target_age_days" => 20, "held_by" => nil, "cooldown_bypass" => false, "advisories" => [] }, puma)
    assert_equal [nil, nil, nil, "the 7-day cooldown", "1.1.5"], uri.values_at("key", "target", "distance", "held_by", "newest")
  end

  def test_what_the_detector_says_about_things_trusted_code_knows_is_thrown_away
    lies = { "key" => "gem:rails:9.9.9", "distance" => "patch", "target_released" => "2020-01-01", "target_age_days" => 2000, "cooldown_bypass" => true,
             "advisories" => [{ "id" => "GHSA-made-up", "criticality" => "low", "title" => "x" }], "held_by" => "nothing", "smuggled" => "<!-- harness-batch -->" }
    rubocop = check(found("rubocop", "1.93.0", "1.94.0", **lies))["candidates"].first

    assert_equal ["gem:rubocop:1.94.0", "minor", "2026-11-30", 30, false, [], nil], rubocop.values_at("key", "distance", "target_released", "target_age_days", "cooldown_bypass", "advisories", "held_by")
    refute rubocop.key?("smuggled")
  end

  def test_a_gem_that_is_not_in_the_lockfile_or_not_at_that_version_is_refused
    assert_equal "\"rails\" is not a gem in the lockfile", refusal(found("rails", "8.1.0", "8.1.1"))
    assert_equal "puma is not locked at 8.1.1", refusal(found("puma", "8.1.1", "8.1.3"))
    assert_match(/is not a gem in the lockfile/, refusal(found("puma\n## Approved", "8.1.2", "8.1.3")))
    assert_match(/is not a gem in the lockfile/, refusal(found(nil, "8.1.2", "8.1.3")))
    assert_equal "1.18.9", check(found("nokogiri", "1.18.8", "1.18.9"))["candidates"].first["target"] # locked for two platforms, one version
  end

  def test_a_target_must_be_a_newer_release_that_rubygems_lists
    assert_equal "puma's target 8.1.2 is not newer than 8.1.2", refusal(found("puma", "8.1.2", "8.1.2"))
    assert_equal "puma's target 8.0.0 is not newer than 8.1.2", refusal(found("puma", "8.1.2", "8.0.0"))
    assert_equal "puma 8.1.9 is not a release rubygems.org lists", refusal(found("puma", "8.1.2", "8.1.9"))
    assert_match(/\Apuma's target \(.*\) is not a version\z/, refusal(found("puma", "8.1.2", "8.1.3 [x](https://example.invalid/)")))
    assert_match(/is not a version/, refusal(found("puma", "8.1.2", "not.a.version!")))
    assert_match(/is not a version/, refusal(found("puma", "8.1.2", "8.1.3\n")))
    assert_match(/is not a version/, refusal(found("puma", "8.1.2", "")))
    assert_match(/puma's installed version .* is not a version/, refusal(found("puma", 8, "8.1.3")))
  end

  def test_a_target_inside_the_cooldown_is_refused_unless_it_fixes_an_advisory
    assert_equal "puma 8.2.0 was released 2 days ago, inside the 7-day cooldown, and fixes no advisory", refusal(found("puma", "8.1.2", "8.2.0", "cooldown_bypass" => true))

    rack = check(found("rack", "3.2.9", "3.2.10"), holes: { "rack" => [RACK_HOLE] })["candidates"].first
    assert_equal [true, 1, [{ "id" => "GHSA-rack", "criticality" => "high", "title" => "Denial of service" }]], rack.values_at("cooldown_bypass", "target_age_days", "advisories")
    assert_equal "minor", check(found("puma", "8.1.2", "8.2.0"), gemfile: "source \"https://rubygems.org\"\n")["candidates"].first["distance"] # no cooldown in the Gemfile
  end

  def test_the_cooldown_is_the_gemfiles_and_not_the_detectors
    detection = { "cooldown_days" => 0, "candidates" => [found("puma", "8.1.2", "8.2.0")] }
    assert_match(/inside the 7-day cooldown/, refusal(detection: detection))
  end

  def test_a_gem_with_a_known_advisory_cannot_be_left_out_or_given_a_target_that_does_not_fix_it
    holes = { "rack" => [RACK_HOLE] }
    assert_equal "it leaves out rack, which the advisory database has an advisory against", refusal(found(*PUMA), holes: holes)

    still_open = RACK_HOLE.merge(patched: [Gem::Requirement.new(">= 3.2.11")])
    assert_equal "rack 3.2.10 doesn't fix GHSA-rack", refusal(found("rack", "3.2.9", "3.2.10"), holes: { "rack" => [still_open] })
    held = check(found("rack", "3.2.9", nil, "held_by" => "the Gemfile requirement ~> 3.2.9"), holes: holes)["candidates"].first
    assert_equal [nil, ["GHSA-rack"]], [held["target"], held["advisories"].map { it["id"] }] # reported, with nothing to move to
  end

  def test_a_detection_that_is_not_a_list_of_distinct_candidates_is_refused
    assert_equal "it isn't a list of candidates", refusal(detection: { "candidates" => "all of them" })
    assert_equal "it isn't a list of candidates", refusal(detection: { "candidates" => [found(*PUMA), "puma"] })
    assert_equal "it isn't a list of candidates", refusal(detection: [])
    assert_equal "it names a gem twice", refusal(found(*PUMA), found(*PUMA))
  end

  def test_groups_and_reasons_stay_the_detectors_word_but_only_as_plain_names_and_text
    assert_equal "puma's groups aren't a list of names", refusal(found(*PUMA, "groups" => ["default", "x <!-- harness-batch -->"]))
    assert_equal "puma's groups aren't a list of names", refusal(found(*PUMA, "groups" => "default"))
    assert_equal "a reason isn't text", refusal(found("uri", "1.1.3", nil, "held_by" => ["x"]))

    uri = check(found("uri", "1.1.3", nil, "groups" => %w[test development], "requirement" => "~> 1.1\n`x`", "held_by" => "the <!-- cooldown -->\u0000 #{"y" * 300}"))["candidates"].first
    assert_equal [%w[development test], "~> 1.1 'x'"], uri.values_at("groups", "requirement")
    assert_equal "the <! cooldown > #{"y" * 182}…", uri["held_by"]
  end

  # The advisory database, read from files as trusted code cloned it.

  def database(files)
    Dir.mktmpdir.tap do |dir|
      files.each { |path, text| FileUtils.mkdir_p(File.dirname(File.join(dir, path))) && File.write(File.join(dir, path), text) }
    end
  end

  def test_the_advisory_database_says_which_versions_are_affected
    db = CheckDetection.advisory_db(database(
      "gems/rack/CVE-2026-1.yml" => "---\ngem: rack\ncve: 2026-1\nghsa: aaaa-bbbb-cccc\ndate: 2026-12-01\ntitle: Denial of service\ncvss_v3: 7.5\npatched_versions:\n  - \"~> 3.1.20\"\n  - \">= 3.2.10\"\nunaffected_versions:\n  - \"< 3.0.0\"\n",
      "gems/rack/CVE-2026-2.yml" => "---\ngem: rack\ncve: 2026-2\ntitle: Old one\ncvss_v2: 5.0\npatched_versions:\n  - \">= 2.0.0, < 2.1.0\"\n  - \">= 2.2.0\"\n",
      "gems/rack/OSVDB-3.yml" => "---\ngem: rack\nosvdb: 3\ntitle: Never fixed\n",
      "gems/puma/CVE-2026-4.yml" => "---\ngem: puma\ncve: 2026-4\ntitle: Other gem\ncvss_v3: 9.8\npatched_versions:\n  - \">= 9.0.0\"\n"))
    ids = ->(name, version) { db.(name, Gem::Version.new(version)).map { [it[:id], it[:criticality]] } }

    assert_equal [["GHSA-aaaa-bbbb-cccc", "high"], ["OSVDB-3", nil]], ids.("rack", "3.2.9")
    assert_equal [["OSVDB-3", nil]], ids.("rack", "3.2.10")
    assert_equal [["OSVDB-3", nil]], ids.("rack", "3.1.21") # an older line that was patched too
    assert_equal [["CVE-2026-2", "medium"], ["OSVDB-3", nil]], ids.("rack", "2.1.0") # unaffected by the first, outside both rules of the second
    assert_equal [["CVE-2026-4", "critical"]], ids.("puma", "8.1.2")
    assert_empty ids.("uri", "1.1.3")
    assert_equal "Denial of service", db.("rack", Gem::Version.new("3.2.9")).first[:title]
    assert db.("rack", Gem::Version.new("3.2.9")).first[:patched].any? { it.satisfied_by?(Gem::Version.new("3.2.10")) }
  end

  def test_releases_are_those_that_can_be_installed_with_their_times
    asked = []
    answer = [{ "number" => "8.1.3", "created_at" => "2026-12-10T12:00:00.000Z", "prerelease" => false, "yanked" => false },
              { "number" => "8.2.0.rc1", "created_at" => "2026-12-20T12:00:00.000Z", "prerelease" => true, "yanked" => false },
              { "number" => "8.1.4", "created_at" => "2026-12-21T12:00:00.000Z", "prerelease" => false, "yanked" => true }]
    releases = CheckDetection.rubygems(get: ->(url) { asked << url and JSON.generate(answer) })

    assert_equal({ "8.1.3" => Time.utc(2026, 12, 10, 12) }, releases.("puma"))
    releases.("puma")
    assert_equal ["https://rubygems.org/api/v1/versions/puma.json"], asked # asked once for each gem
  end
end

# frozen_string_literal: true

require "json"

# Is the state of main, before any change, good enough to attempt this plan?
#
# Normally every check must pass first, or a failure afterwards means nothing. There is one
# exception: when main fails the advisory check, and every advisory it reports is against a gem
# this plan upgrades. Then the plan is the fix, and refusing to start would leave main red forever.
#
#   ruby baseline.rb <run directory>     # exit 0 if acceptable, 1 if not; prints why
module Baseline
  module_function

  def failed(run) = Dir["#{run}/gates-before/*.result"].select { |f| File.read(f).strip != "pass" }.map { |f| File.basename(f, ".result") }.sort

  # Returns [acceptable, explanation].
  def verdict(run)
    failing = failed(run)
    return [true, "every check passed"] if failing.empty?
    return [false, "these checks fail on main: #{failing.join(", ")}"] unless failing == ["audit"]

    plan = JSON.parse(File.read("#{run}/plan.json"))
    planned = plan["gems"].select { |g| (g["advisories"] || []).any? }.map { |g| g["name"] }
    reported = File.read("#{run}/gates-before/audit.txt").scan(/^Name: (\S+)$/).flatten.uniq
    others = reported - planned
    return [false, "main has advisories this plan doesn't fix: #{others.join(", ")}"] if others.any? || reported.empty?

    [true, "main fails only the advisory check, for #{reported.join(", ")}, which this plan fixes"]
  end
end

if $PROGRAM_NAME == __FILE__
  ok, why = Baseline.verdict(ARGV.fetch(0).chomp("/"))
  puts why
  exit(ok ? 0 : 1)
end

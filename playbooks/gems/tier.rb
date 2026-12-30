# frozen_string_literal: true

# The risk tier of a candidate gem upgrade, computed from the detector's facts. This is a rule, not
# a judgment: the same facts always give the same tier, and no model is asked.
#
#   0  patch, development or test only            -> pull request, ready
#   1  patch to a runtime gem;
#      minor, development or test only            -> pull request, ready
#   2  minor to a runtime gem; any major;
#      anything with an advisory                  -> pull request, draft, flagged for a person
#   3  Rails, and the project's sensitive list    -> not attempted, only reported
#
# Tiers 0 and 1 are routine: they go together in the project's one batch, unless the project
# says a gem always gets a pull request of its own.
module Tier
  RAILS = %w[rails railties actioncable actionmailbox actionmailer actionpack actiontext actionview
             activejob activemodel activerecord activestorage activesupport].freeze
  # The only groups that lower a tier. Any other group, or none, is treated as runtime: a gem in
  # a group these rules haven't heard of ("staging", "worker") may well run in production.
  NOT_RUNTIME_GROUPS = %w[development test].freeze

  def self.runtime?(groups) = groups.to_a.empty? || (groups - NOT_RUNTIME_GROUPS).any?

  # Returns [tier, reasons], or [nil, [why]] when there is nothing to attempt.
  def self.for(candidate, sensitive: [])
    return [nil, ["held by #{candidate["held_by"]}"]] unless candidate["target"]
    return [3, ["part of Rails"]] if RAILS.include?(candidate["name"])
    return [3, ["on this project's sensitive list"]] if sensitive.include?(candidate["name"])

    runtime = runtime?(candidate["groups"])
    where = runtime ? "runtime" : "development or test only"
    tier = case candidate["distance"]
    when "major" then 2
    when "minor" then runtime ? 2 : 1
    when "patch" then runtime ? 1 : 0
    else return [2, ["a step of unknown size (#{candidate["distance"].inspect}), #{where}"]] # unknown is never the small one
    end
    reasons = ["#{candidate["distance"]}, #{where}"]
    if candidate["advisories"].any?
      tier = 2
      reasons << "fixes #{candidate["advisories"].size} known #{candidate["advisories"].size == 1 ? "advisory" : "advisories"}"
    end
    reasons << "inside the cooldown, allowed because it fixes an advisory" if candidate["cooldown_bypass"]
    [tier, reasons]
  end

  # May this candidate go in the project's batch? Only what the table above calls ready, and not
  # a gem on the project's `alone` list. Anything without a tier is not routine.
  def self.routine?(candidate, alone: [])
    !candidate["tier"].nil? && candidate["tier"] <= 1 && !alone.include?(candidate["name"])
  end
end

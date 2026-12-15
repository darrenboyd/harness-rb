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
module Tier
  RAILS = %w[rails railties actioncable actionmailbox actionmailer actionpack actiontext actionview
             activejob activemodel activerecord activestorage activesupport].freeze
  RUNTIME_GROUPS = %w[default production].freeze

  # Returns [tier, reasons], or [nil, [why]] when there is nothing to attempt.
  def self.for(candidate, sensitive: [])
    return [nil, ["held by #{candidate["held_by"]}"]] unless candidate["target"]
    return [3, ["part of Rails"]] if RAILS.include?(candidate["name"])
    return [3, ["on this project's sensitive list"]] if sensitive.include?(candidate["name"])

    runtime = (candidate["groups"] & RUNTIME_GROUPS).any?
    where = runtime ? "runtime" : "development or test only"
    tier = case candidate["distance"]
    when "major" then 2
    when "minor" then runtime ? 2 : 1
    else runtime ? 1 : 0
    end
    reasons = ["#{candidate["distance"]}, #{where}"]
    if candidate["advisories"].any?
      tier = 2
      reasons << "fixes #{candidate["advisories"].size} known #{candidate["advisories"].size == 1 ? "advisory" : "advisories"}"
    end
    reasons << "inside the cooldown, allowed because it fixes an advisory" if candidate["cooldown_bypass"]
    [tier, reasons]
  end
end

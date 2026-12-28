# frozen_string_literal: true

# Turn "attempt these gems" into a plan, from a tiered detection file. Refuses anything that isn't
# a candidate the detector found, so a gem name can't be made up on the command line.
#
#   ruby attempt_plan.rb <detection.json> <gem> [<gem>...]   # prints the plan as JSON
#   ruby attempt_plan.rb <detection.json> --lift-hold <gem>  # re-check a Gemfile version hold
#   ruby attempt_plan.rb <detection.json> --batch <gem>...   # the project's batch of routine upgrades
#
# A batch is made only of gems the tiered detection calls routine. One that isn't refuses the
# whole plan: what goes in a batch is decided by the tier rules, never by whoever names the gems.
#
# A hold is a requirement in the Gemfile that keeps a gem back, put there for a reason that may no
# longer be true. Lifting one is always tier 2: a person decided on it, so a person looks.

require "json"

lift = ARGV.delete("--lift-hold")
batch = ARGV.delete("--batch")
abort "refusing: a batch never lifts a hold" if lift && batch
path, *names = ARGV
abort "usage: attempt_plan.rb <detection.json> <gem> [<gem>...]" if names.empty?
detection = JSON.parse(File.read(path))
by_name = detection["candidates"].to_h { |c| [c["name"], c] }

gems = names.map do |name|
  c = by_name[name] or abort "refusing: #{name} is not a candidate in #{path}"
  if lift
    abort "refusing: #{name} is not held by a Gemfile requirement" unless c["held_by"].to_s.start_with?("the Gemfile requirement")
    c = c.merge("target" => c["newest"], "tier" => 2, "tier_reasons" => ["lifts #{c["held_by"]}"], "held_requirement" => c["requirement"])
  end
  abort "refusing: #{name} has no target (#{c["tier_reasons"]&.join("; ")})" unless c["target"]
  abort "refusing: #{name} is tier 3 (#{c["tier_reasons"].join("; ")}); tier 3 is reported, not attempted" if c["tier"] == 3
  abort "refusing: #{name} has no tier; run playbooks/gems/add-tiers on the detection first" unless c["tier"]
  abort "refusing: #{name} is not routine (tier #{c["tier"]}: #{c["tier_reasons"].join("; ")}), so it can't go in a batch" if batch && c["routine"] != true
  c.slice("key", "name", "installed", "target", "distance", "groups", "tier", "tier_reasons", "advisories", "cooldown_bypass", "held_requirement", "target_age_days")
end

# A fix for an advisory may be younger than the project's cooldown. The cooldown is then shortened
# for the run, and only as far as it must be: to the age of the youngest such target, in whole
# days. Switched off altogether, bundler would take the newest release, past the target. An age
# that isn't a whole number of days or more is not known, and then it is switched off: the gate
# still refuses a gem that went further than its target.
ages = gems.select { |g| g["cooldown_bypass"] }.map { |g| g["target_age_days"] }
cooldown = ages.all? { |age| age.is_a?(Integer) && age >= 0 } ? ages.min : 0
puts JSON.pretty_generate(
  app: detection["app"], detected_at: detection["detected_at"], gems: gems, lift_hold: !lift.nil?, batch: !batch.nil?,
  tier: gems.map { |g| g["tier"] }.max, # a change is as risky as its riskiest part
  cooldown_bypass: gems.any? { |g| g["cooldown_bypass"] },
  cooldown: (cooldown unless ages.empty?) # the cooldown for this run, in days; nil when the project's own applies
)

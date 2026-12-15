# frozen_string_literal: true

# Exit 0 if the run's diff moves at least one planned gem, 1 if not.
#
#   ruby planned_moved.rb <run directory>

require "json"
run = ARGV.fetch(0)
planned = JSON.parse(File.read("#{run}/plan.json"))["gems"].map { |g| g["name"] }
moved = File.read("#{run}/changes.diff").scan(/^\+ {4}(\S+) \(\S+\)\s*$/).flatten
exit((planned & moved).any? ? 0 : 1)

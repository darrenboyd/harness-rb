# frozen_string_literal: true

# Write up an attempt from the files it left: what was planned, what the lockfile shows actually
# moved, and what each check said before and after.
#
#   ruby attempt_report.rb <run directory> <outcome>   # writes attempt.json, prints a summary

require "json"

run, outcome = ARGV
plan = JSON.parse(File.read("#{run}/plan.json"))

# What moved, read from the lockfile's diff and not from what was asked for. In a lockfile, a
# resolved gem is a line indented four spaces: "    rack (3.2.9)".
removed, added = {}, {}
File.read("#{run}/changes.diff").each_line do |line|
  next unless (m = line.match(/\A([-+]) {4}(\S+) \((\S+)\)\s*\z/))
  (m[1] == "-" ? removed : added)[m[2]] = m[3][/\A[^-]+/] # "1.7.1-x86_64-linux" is version 1.7.1, for one platform
end
moved = (removed.keys | added.keys).sort.map { |name| { name: name, from: removed[name], to: added[name] } }

planned = plan["gems"].map do |g|
  g.slice("name", "installed", "target").merge("now" => added[g["name"]] || g["installed"])
end

SUMMARY = {
  "rspec" => /^\d+ examples?, .*$/, "rubocop" => /^\d+ files? inspected.*$/,
  "audit" => /^(No vulnerabilities found|Vulnerabilities found!)$/
}.freeze
gates = %w[before after].to_h do |at|
  results = Dir["#{run}/gates-#{at}/*.result"].sort.to_h do |file|
    name = File.basename(file, ".result")
    text = File.read(file.sub(/\.result\z/, ".txt")).gsub(/\e\[[\d;]*m/, "")
    [name, { passed: File.read(file).strip == "pass", summary: text[SUMMARY[name] || /\A\z/] }]
  end
  [at, results.empty? ? nil : results]
end

report = {
  run: File.basename(run), outcome: outcome, base: File.read("#{run}/base-commit").strip,
  tier: plan["tier"], planned: planned, moved: moved, gates: gates, model_cost_usd: 0
}
File.write("#{run}/attempt.json", "#{JSON.pretty_generate(report)}\n")

puts "#{report[:run]}  #{outcome}  (tier #{plan["tier"]}, no model)"
planned.each do |g|
  landed = if g["now"] == g["installed"] then "   did not move"
  elsif g["now"] != g["target"] then "   bundler settled on #{g["now"]}"
  end
  puts "  planned  #{g["name"]} #{g["installed"]} -> #{g["target"]}#{landed}"
end
moved.each { |m| puts "  moved    #{m[:name]} #{m[:from] || "(new)"} -> #{m[:to] || "(removed)"}" }
puts "  baseline #{File.read("#{run}/baseline.txt").strip}" if File.exist?("#{run}/baseline.txt") && !File.read("#{run}/baseline.txt").start_with?("every check")
gates.each do |at, results|
  next puts("  #{at.ljust(7)}  not run") unless results
  puts "  #{at.ljust(7)}  " + results.map { |name, r| "#{name} #{r[:passed] ? "pass" : "FAIL"}" }.join("   ")
end

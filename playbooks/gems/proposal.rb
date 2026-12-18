# frozen_string_literal: true

require "digest"
require "json"
require "yaml"
require_relative "baseline"

# Everything a pull request for a gem upgrade says, written by code from a run's record: its
# title, branch, commit message and body. No model writes any of it. Where an agent was involved,
# its words appear once, quoted, under a heading that calls them a claim.
#
# A run can be proposed only if the record shows all of: a plan, checks that passed before and
# after, guards that passed, and (for an agent's run) a claim consistent with its diff.
class Proposal
  Refused = Class.new(StandardError)
  attr_reader :run, :plan, :guards

  def initialize(run)
    @run = run.chomp("/")
    @plan = read("plan.json") or refuse "there is no plan, so this run wasn't part of the gem-upgrade job"
    refuse "this run was planted for a test and is not a real change" if File.exist?("#{@run}/planted")
    @guards = read("guards.json") or refuse "the guards haven't been run on it"
    refuse "the guards failed: #{@guards["guards"].reject { |g| g["passed"] }.map { |g| g["guard"] }.join("; ")}" unless @guards["passed"]
    %w[before after].each { |at| refuse "the checks were not run #{at} the change" if gates(at).empty? }
    base_ok, base_why = Baseline.verdict(@run)
    refuse "the baseline wasn't acceptable: #{base_why}" unless base_ok
    failed = gates("after").reject { |_, r| r[:passed] }.keys
    refuse "these checks failed after the change: #{failed.join(", ")}" if failed.any?
    if agent?
      refuse "the agent's claim didn't match its diff: #{verdict["findings"].join("; ")}" unless verdict["consistent"]
      refuse "the agent reported #{claim["status"]}, not done" unless claim["status"] == "done"
    else
      refuse "the attempt came out #{attempt["outcome"]}, not clean" unless attempt["outcome"] == "clean"
    end
  end

  def agent? = File.exist?("#{run}/events.jsonl")
  def run_id = File.basename(run)
  def base = File.read("#{run}/base-commit").strip
  def tier = guards["tier"]
  def draft? = tier >= 2 # tier 2 is opened as a draft: a person decides whether it's ready at all
  def planned_moves = guards["moves"].select { |m| m["why"] == "planned" }
  def other_moves = guards["moves"].reject { |m| m["why"] == "planned" }
  def advisories = plan["gems"].flat_map { |g| g["advisories"] || [] }

  # Every gem and its version. A large family would make a name too long to push, so it is named
  # for its first gem, with a digest of them all to keep it from being taken for another.
  def topic
    gems = planned_moves.map { |m| "#{m["name"]}-#{m["to"]}" }
    name = gems.join("-")
    name = "#{gems.first}-and-#{gems.size - 1}-more-#{Digest::SHA256.hexdigest(name)[0, 8]}" if name.size > 120
    "gem-#{name}".downcase.gsub(/[^a-z0-9.-]/, "-")
  end

  def title
    moves = planned_moves.map { |m| "#{m["name"]} from #{m["from"]} to #{m["to"]}" }
    list = moves.size > 2 ? "#{moves[0..-2].join(", ")} and #{moves.last}" : moves.join(" and ")
    list = "#{moves.first} and #{moves.size - 1} gems that go with it" if list.size > 180 # GitHub takes 256 characters
    return "Lift the hold on #{planned_moves.map { |m| m["name"] }.join(" and ")}: #{list}" if plan["lift_hold"]
    advisories.any? ? "Update #{list} for security advisories" : "Bump #{list}"
  end

  def commit_message
    <<~MSG
      #{title}

      Tier #{tier}. #{agent? ? "An upgrade that broke a check, repaired by an agent." : "Made by a script; no model was used."}

      Harness-Run: #{run_id}
      Harness-Base: #{base}
      Harness-Tier: #{tier}
    MSG
  end

  def body
    project = JSON.parse(File.read("#{run}/project.json")) # the project's own settings, as read from main for this run
    reasons = plan["gems"].flat_map { |g| g["tier_reasons"] }.uniq + guards["tier_raised_because"]
    <<~BODY
      ## #{title}

      **Tier #{tier}**: #{reasons.join("; ")}. #{draft? ? "Opened as a draft: it needs a person to decide it's ready, and to merge it." : "Needs a person to merge it."}

      ### What changed

      #{guards["moves"].map { |m| "- `#{m["name"]}` #{m["from"]} → #{m["to"]} (#{m["why"]})" }.join("\n")}
      #{(guards["files"] - ["Gemfile.lock"]).map { |f| "- `#{f}`" }.join("\n")}
      #{advisories.map { |a| "- Fixes #{a["id"]} (#{a["criticality"] || "unrated"}): #{a["title"]}" }.join("\n")}

      ### Evidence

      CI on this pull request is the evidence that counts. The rest is what the harness saw before opening it.

      - Checks on `main` at `#{base[0, 7]}`, before the change: #{check_line("before")}
      - The same checks after the change, run by the harness: #{check_line("after")}
      - Guards, all passed: #{guards["guards"].map { |g| g["guard"] }.join(" · ")}

      ### Not verified

      #{(project["not_verified"] + ["JavaScript pins were not audited by the harness (CI does that)"]).map { |line| "- #{line}" }.join("\n")}

      ### #{agent? ? "The agent's notes (a claim, not evidence)" : "How it was made"}

      #{agent? ? claim["summary"].lines.map { |l| "> #{l}" }.join : "By a script: `bundle update --conservative`, on a fresh clone in a container. No model was used."}

      Run `#{run_id}` · #{agent? ? format("agent, %d turns, $%.3f%s", verdict["turns"], verdict["cost_usd"], denied_note) : "no model, $0"} · detected #{plan["detected_at"]}

      #{markers}
    BODY
      .gsub(/\n{3,}/, "\n\n")
  end

  # The pieces of work this run answers.
  def keys = plan["gems"].map { |g| g["key"] }

  # Hidden lines the harness reads back later, to recognise work it has already proposed: one for
  # each piece of work this pull request answers, and one for each gem it moves.
  def markers
    (keys.map { |key| "<!-- harness-key: #{key} -->" } +
      guards["moves"].map { |m| "<!-- harness-move: #{m["name"]} #{m["to"]} -->" }).join("\n")
  end

  private

  def refuse(why) = raise(Refused, why)
  def read(name) = File.exist?("#{run}/#{name}") ? JSON.parse(File.read("#{run}/#{name}")) : nil
  def attempt = @attempt ||= read("attempt.json") || refuse("there is no attempt record")
  def claim = @claim ||= read("result.json") || refuse("the agent left no structured result")
  # Tool calls the sandbox refused the agent. Not a fault in itself, so it is said and not judged.
  def denied_note = verdict["denials"].to_i.positive? ? ", #{verdict["denials"]} tool call#{"s" unless verdict["denials"] == 1} denied" : ""
  def verdict = @verdict ||= read("verdict.json") || refuse("the agent's claim was never checked")

  SUMMARY = { "rspec" => /^\d+ examples?, .*$/, "rubocop" => /^\d+ files? inspected.*$/, "audit" => /^No vulnerabilities found$/ }.freeze

  def gates(at)
    Dir["#{run}/gates-#{at}/*.result"].sort.to_h do |file|
      name = File.basename(file, ".result")
      text = File.read(file.sub(/\.result\z/, ".txt")).gsub(/\e\[[\d;]*m/, "")
      [name, { passed: File.read(file).strip == "pass", summary: text[SUMMARY[name] || /\A\z/] }]
    end
  end

  def check_line(at)
    gates(at).map do |name, r|
      note = r[:summary] || (name == "audit" && !r[:passed] ? "advisories against #{File.read("#{run}/gates-#{at}/audit.txt").scan(/^Name: (\S+)$/).flatten.uniq.join(", ")}" : nil)
      "#{name} #{r[:passed] ? "✅" : "❌"}#{note ? " (#{note})" : ""}"
    end.join(" · ")
  end
end

# frozen_string_literal: true

require "digest"
require "json"
require "yaml"
require "time"
require_relative "baseline"
require_relative "tier"
require_relative "../../gate/plain"

# Everything a pull request for a gem upgrade says, written by code from a run's record: its
# title, branch, commit message and body. No model writes any of it. Where an agent was involved,
# its words appear once, as code, under a heading that calls them a claim.
#
# Some of what the body shows came through a container: a model's summary, an advisory's title,
# a check's output. The harness later reads hidden lines in this body as its own record, so
# none of that text may pose as one, or as the harness's words. Three things keep it so:
# names, versions and keys must look like names, or the run is refused; every other such
# string is shown only as code (gate/plain.rb); and the finished body must hold exactly the
# hidden lines written here, or the run is refused.
#
# A run can be proposed only if the record shows all of: a plan, checks that passed before and
# after, guards that passed, and (for an agent's run) a claim consistent with its diff.
#
# A batch of routine upgrades is one pull request for a project, marked as such in its body. It
# is done again, in place, when another routine gem turns up, so what it holds can change.
class Proposal
  Refused = Class.new(StandardError)
  BATCH_MARK = "<!-- harness-batch -->"
  RATINGS = %w[none low medium high critical].freeze # an advisory's rating, as the audit gives it
  attr_reader :run, :plan, :guards

  def initialize(run)
    @run = run.chomp("/")
    @plan = read("plan.json") or refuse "there is no plan, so this run wasn't part of the gem-upgrade job"
    refuse "this run was planted for a test and is not a real change" if File.exist?("#{@run}/planted")
    @guards = read("guards.json") or refuse "the guards haven't been run on it"
    refuse "the guards failed: #{@guards["guards"].reject { |g| g["passed"] }.map { |g| g["guard"] }.join("; ")}" unless @guards["passed"]
    odd = (@guards["moves"].flat_map { |m| m.values_at("name", "from", "to").compact } + keys).reject { |word| Plain.word?(word) }
    refuse "these don't look like a gem's name, a version or a key: #{odd.map { |word| word.inspect[0, 40] }.join(", ")}" if odd.any?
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
  def batch? = plan["batch"] == true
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
    return "gems-routine-#{run_id}" if batch? # named for the run that opened it; a redo keeps the name
    gems = planned_moves.map { |m| "#{m["name"]}-#{m["to"]}" }
    name = gems.join("-")
    name = "#{gems.first}-and-#{gems.size - 1}-more-#{Digest::SHA256.hexdigest(name)[0, 8]}" if name.size > 120
    "gem-#{name}".downcase.gsub(/[^a-z0-9.-]/, "-")
  end

  def title
    return "Routine gem updates: #{planned_moves.size} gem#{"s" unless planned_moves.size == 1}" if batch?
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

  # previous: for a batch done again, what the pull request moved before: { name => version }.
  def body(previous: nil, now: Time.now)
    project = JSON.parse(File.read("#{run}/project.json")) # the project's own settings, as read from main for this run
    reasons = plan["gems"].flat_map { |g| g["tier_reasons"] }.uniq + guards["tier_raised_because"]
    detected = begin
      Time.iso8601(plan["detected_at"].to_s).utc.iso8601
    rescue ArgumentError
      refuse "the plan's detection time isn't a time"
    end
    text = <<~BODY
      ## #{title}

      **Tier #{tier}**: #{reasons.join("; ")}. #{draft? ? "Opened as a draft: it needs a person to decide it's ready, and to merge it." : "Needs a person to merge it."}

      #{redone(previous, now)}

      ### What changed

      #{batch? ? batch_table : guards["moves"].map { |m| "- `#{m["name"]}` #{m["from"]} → #{m["to"]} (#{m["why"]})" }.join("\n")}
      #{(guards["files"] - ["Gemfile.lock"]).map { |f| "- #{Plain.line(f)}" }.join("\n")}
      #{advisories.map { |a| "- Fixes #{Plain.line(a["id"], limit: 40)} (#{RATINGS.include?(a["criticality"]) ? a["criticality"] : "unrated"}): #{Plain.line(a["title"])}" }.join("\n")}

      ### Evidence

      CI on this pull request is the evidence that counts. The rest is what the harness saw before opening it.

      - Checks on `main` at `#{base[0, 7]}`, before the change: #{check_line("before")}
      - The same checks after the change, run by the harness: #{check_line("after")}
      - Guards, all passed: #{guards["guards"].map { |g| g["guard"] }.join(" · ")}

      ### Not verified

      #{(project["not_verified"] + ["JavaScript pins were not audited by the harness (CI does that)"]).map { |line| "- #{line}" }.join("\n")}

      ### #{agent? ? "The agent's notes (a claim, not evidence)" : "How it was made"}

      #{agent? ? Plain.block(claim["summary"]) : "By a script: `bundle update --conservative`, on a fresh clone in a container. No model was used.#{" Every gem here is routine: a patch, or a minor step in a gem only development or test loads." if batch?}"}

      Run `#{run_id}` · #{agent? ? format("agent, %d turns, $%.3f%s", verdict["turns"], verdict["cost_usd"], denied_note) : "no model, $0"} · detected #{detected}

      #{markers}
    BODY
    text = text.gsub(/\n{3,}/, "\n\n")
    refuse "the body would hold a hidden line the harness didn't write" unless text.scan("<!--").size == markers.lines.size

    text
  end

  # The pieces of work this run answers.
  def keys = plan["gems"].map { |g| g["key"] }

  # Hidden lines the harness reads back later, to recognise work it has already proposed: one for
  # each piece of work this pull request answers, and one for each gem it moves.
  def markers
    (keys.map { |key| "<!-- harness-key: #{key} -->" } +
      guards["moves"].map { |m| "<!-- harness-move: #{m["name"]} #{m["to"]} -->" } + (batch? ? [BATCH_MARK] : [])).join("\n")
  end

  # Why this run may not replace what an open pull request holds, from that pull request's body;
  # nil when it may. A single upgrade is replaced only by the same work, or less of it. The batch
  # is replaced only by a batch, which may hold different gems: that is what a batch is for.
  def refusal_to_replace(body)
    was_batch = body.to_s.include?(BATCH_MARK)
    return "it is the project's batch, and this run is not a batch" if was_batch && !batch?
    return "this run is a batch, and it is not the project's batch" if batch? && !was_batch
    return nil if batch?

    other = keys - body.to_s.scan(/<!-- harness-key: (\S+) -->/).flatten
    "it isn't for #{other.join(", ")}" if other.any?
  end

  private

  # Every planned gem as a row, runtime gems first: those are the ones worth a look in the app.
  # Then whatever else had to move with them. The step is read from the lockfile, not the plan.
  def batch_table
    runtime = ->(name) { Tier.runtime?(plan["gems"].find { |g| g["name"] == name }["groups"]) }
    rows = planned_moves.sort_by { |m| [runtime.(m["name"]) ? 0 : 1, m["name"]] }.map do |m|
      "| [`#{m["name"]}`](https://rubygems.org/gems/#{m["name"]}/versions/#{m["to"]}) | #{m["from"]} | #{m["to"]} | #{m["distance"]} | #{runtime.(m["name"]) ? "runtime" : "development or test"} |"
    end
    others = other_moves.map { |m| "- `#{m["name"]}` #{m["from"]} → #{m["to"]} (#{m["why"]})" }
    (["| Gem | From | To | Step | Loaded in |", "|---|---|---|---|---|"] + rows + (others.any? ? ["", "Moved with them:", ""] + others : [])).join("\n")
  end

  # For a batch done again: what joined it, what moved on to a newer version, and what left.
  def redone(previous, now)
    return "" unless previous

    previous = previous.select { |name, version| Plain.word?(name) && Plain.word?(version) } # read from the old body
    to = planned_moves.to_h { |m| [m["name"], m["to"]] }
    added = (to.keys - previous.keys).sort.map { |name| "`#{name}` #{to[name]}" }
    newer = (to.keys & previous.keys).select { |name| to[name] != previous[name] }.sort.map { |name| "`#{name}` #{previous[name]} → #{to[name]}" }
    gone = (previous.keys - guards["moves"].map { |m| m["name"] }).sort.map { |name| "`#{name}`" }
    changes = [("added #{added.join(", ")}" if added.any?), ("now a newer version of #{newer.join(", ")}" if newer.any?), ("no longer includes #{gone.join(", ")}" if gone.any?)].compact
    "Done again on #{now.utc.strftime("%Y-%m-%d")}: #{changes.any? ? changes.join("; ") : "the same gems, on a newer main"}."
  end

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
      "#{Plain.word?(name) ? name : Plain.line(name, limit: 40)} #{r[:passed] ? "✅" : "❌"}#{note ? " (#{Plain.line(note)})" : ""}" # the check's own output
    end.join(" · ")
  end
end

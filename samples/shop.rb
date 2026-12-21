# The sample harness: one invented app, "shop", and one job's work on it, written by hand in the
# shape the harness really records. `bin/rails harness:samples` runs this against the sample
# database, after emptying it, and the pages under /samples read the result.
#
# Two stories:
#
#   io-console 0.9.5 → 0.9.6   a patch a script made, the checks passed, a person merged it
#   pagy 9.4.0 → 43.8.9        a major upgrade that broke the app, and a model's repair
#
# The rows are made here; each run's files (its checks, its diff, the model's event stream) are
# in samples/runs/<record>, and what a run cost and pushed is read from them, as it is for a real one.
#
# Times count back from now, so the samples always look a few days old.

day = 3.days.ago.localtime.beginning_of_day # the machine's own morning: a run's page shows local times
at = ->(time, days = 0) { day + days.days + Time.zone.parse(time).seconds_since_midnight }
versions = { policy_version: "3af628f972c8", harness_commit: "sample" }

Project.create!(name: "shop", owner: "acme", repo: "shop")

work = lambda do |name, from, to, distance, tier, state, reason, pull: nil, seen: "06:00:05", **facts|
  WorkItem.create!(key: "shop:gem:#{name}:#{to}", project: "shop", job_type: "gem_upgrade", title: "#{name} #{from} → #{to}", state:, tier:, reason:,
                   pull_number: pull, created_at: at.("06:00:05"), last_seen_at: at.(seen),
                   facts: { "name" => name, "installed" => from, "target" => to, "distance" => distance, "groups" => [ "default" ],
                            "tier_reasons" => [ "#{distance}, runtime" ], "advisories" => [] }.merge(facts.stringify_keys))
end
io_console = work.("io-console", "0.9.5", "0.9.6", "patch", 1, "merged", "proposed in a-io-console", pull: 11)
pagy = work.("pagy", "9.4.0", "43.8.9", "major", 2, "merged", "proposed in r-pagy", pull: 12)
work.("stripe", "15.2.0", "16.0.0", "major", 3, "needs_human", "tier 3: on this project's sensitive list", seen: "06:00:05", tier_reasons: [ "tier 3: on this project's sensitive list" ])

# One run: its row, what trusted code wrote down as it went, and what its files say.
run = lambda do |kind, record, items, outcome, started, finished, events, budget: 0, ci_at: nil, detail: nil|
  Run.create!(kind:, record:, project: "shop", work_items: items, state: "finished", outcome:, detail:, budget_usd: budget, was: "queued",
              started_at: at.(started), finished_at: at.(finished), prompt_version: ("929d74613f7f" if kind == "repair"), **versions).tap do |made|
    events.each { |time, event, summary| made.log(event, summary, at: at.(time)) }
    made.import_agent_events(at: at.(finished))
    made.log("finished", "#{outcome.tr("_", " ")}; #{items.map { "#{it.title} is now #{Run::NEXT_STATE.fetch(outcome, "queued").tr("_", " ")}" }.join(", ")}", at: at.(finished))
    made.update!(**made.send(:facts_from_record))
    made.update!(ci_state: "passed", ci_read_at: at.(ci_at), ci_checks: %w[lint security test].map { { "name" => it, "result" => "success" } }) if ci_at
  end
end

run.("attempt", "a-io-console", [ io_console ], "proposed", "06:00:21", "06:02:19", [
  [ "06:00:21", "started", "attempt of io-console 0.9.5 → 0.9.6" ],
  [ "06:00:21", "step", "control/attempt detections/shop.json io-console (limit 25 minutes)" ],
  [ "06:02:10", "step_ended", "control/attempt ended normally after 109 s" ],
  [ "06:02:10", "step", "control/propose runs/a-io-console --push (limit 5 minutes)" ],
  [ "06:02:19", "step_ended", "control/propose ended normally after 9 s" ]
], ci_at: "06:10:00")

run.("attempt", "a-pagy", [ pagy ], "broke", "06:02:20", "06:04:31", [
  [ "06:02:20", "started", "attempt of pagy 9.4.0 → 43.8.9" ],
  [ "06:02:20", "step", "control/attempt detections/shop.json pagy (limit 25 minutes)" ],
  [ "06:04:31", "step_ended", "control/attempt ended normally after 131 s" ]
], detail: "a-pagy  broke  (tier 2, no model)\n  before   audit pass   brakeman pass   rspec pass   rubocop pass\n  after    audit pass   brakeman pass   rspec FAIL   rubocop pass")

run.("repair", "r-pagy", [ pagy ], "proposed", "06:04:31", "06:07:20", [
  [ "06:04:31", "started", "repair of pagy 9.4.0 → 43.8.9, allowed to spend $2.00" ],
  [ "06:04:31", "step", "control/repair runs/a-pagy (limit 40 minutes)" ],
  [ "06:07:12", "step_ended", "control/repair ended normally after 161 s" ],
  [ "06:07:12", "step", "control/propose runs/r-pagy --push (limit 5 minutes)" ],
  [ "06:07:20", "step_ended", "control/propose ended normally after 8 s" ]
], budget: 2, ci_at: "06:10:00")

# The job those runs were made in: what the dispatcher decided for every gem it was shown.
decisions = [
  [ "attempt", "io-console", "patch, runtime", true ],
  [ "attempt", "pagy", "major, runtime", true ],
  [ "report", "stripe", "tier 3: on this project's sensitive list", nil ]
]
JobRecord.create!(started_by: "schedule", started_at: at.("06:00:00"), finished_at: at.("06:07:21"), harness_commit: "sample", projects: [ {
  "name" => "shop", "started_at" => at.("06:00:00").utc.iso8601, "finished_at" => at.("06:07:21").utc.iso8601,
  "decisions" => decisions.map { |action, gem, reason, reached| { "action" => action, "gems" => [ gem ], "reason" => reason, "reached" => reached }.compact },
  "lines" => <<~SAID.lines(chomp: true)
    shop at 4c1d9e0: 3 gems behind, 3 can move, cooldown 0 days
    0 harness pull request(s) open, of 10 ever
      attempt  io-console                         patch, runtime
      attempt  pagy                               major, runtime
      report   stripe                             tier 3: on this project's sensitive list

    == io-console
    a-io-console  ok  (tier 1, no model)
      before   audit pass   brakeman pass   rspec pass   rubocop pass
      after    audit pass   brakeman pass   rspec pass   rubocop pass
    guards: all passed   tier 1
    title:  Bump io-console from 0.9.5 to 0.9.6
    branch: harness/gem-io-console-0.9.6
    opened #11

    == pagy
    a-pagy  broke  (tier 2, no model)
      before   audit pass   brakeman pass   rspec pass   rubocop pass
      after    audit pass   brakeman pass   rspec FAIL   rubocop pass
    guards: all passed   tier 2
    claim: done  changed: 5 files  denials: 1  consistent
    r-pagy  exit 0
      after   audit pass
      after   brakeman pass
      after   rspec pass
      after   rubocop pass
    guards: all passed   tier 2
    title:  Bump pagy from 9.4.0 to 43.8.9
    branch: harness/gem-pagy-43.8.9
    draft:  true
    opened #12 (draft)
  SAID
} ])

# What became of the two pull requests. A sample's pull request is on no site, so it has no address.
pull = lambda do |number, title, tier, size, by_model, merged|
  Proposal.create!(project: "shop", number:, url: "", title:, state: "merged", tier:, size:, by_model:, edited: false,
                   opened_at: at.("06:07:20"), merged_at: at.(merged, 1), settled_at: at.(merged, 1))
end
pull.(11, "Bump io-console from 0.9.5 to 0.9.6", 1, "patch", false, "09:12:00")
pull.(12, "Bump pagy from 9.4.0 to 43.8.9", 2, "major", true, "09:40:00")

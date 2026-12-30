require "open3"
require Rails.root.join("gate/github_app")
require Rails.root.join("gate/pulls")
require Rails.root.join("playbooks/gems/decide")

# The gem-upgrade job for one project, start to finish. This is what a schedule runs.
#
#   GemJob.new(project: Project.find_by!(name: "shop"), push: true).call
#
# Detect what could move. Read what GitHub knows. Decide what to do given what has already been
# tried. Close the open pull requests main has overtaken, and bring up to date the ones it
# has moved past without affecting.
# Then, for a bounded amount of work: refresh a pull request main's changes could affect, or
# attempt an upgrade with no model; if that breaks a check, let an agent repair it; if the
# record clears it, propose it.
#
# The steps themselves are scripts (playbooks/gems/ and gate/), each run as a separate process: they are the
# hands. This class is the part that knows what has been done and what to do next, and it keeps
# that in the database: every try is a Run, and every piece of work is a WorkItem whose state
# changes as the work does.
#
# It is also what makes a run certain to end. Every script is given a wall-clock limit and killed
# when it passes it. A run's lease is renewed before each script for a little longer than that
# script may take, so a lease that expires means this process itself has gone, and the next job
# to start clears the dead run away before doing anything else.
class GemJob
  BaseBroken = Class.new(StandardError)

  # The longest each script may run. Enforced from here, outside the script and outside the container.
  LIMITS = { "playbooks/gems/detect" => 10.minutes, "playbooks/gems/attempt" => 25.minutes, "playbooks/gems/repair" => 40.minutes, "gate/propose" => 5.minutes,
             "worker/cleanup" => 2.minutes }.freeze
  LEASE_MARGIN = 2.minutes # a lease outlasts the step it covers, so "expired" can only mean "nobody is running it"

  # Run a script from the repo root, outside this app's bundle, for no longer than its limit.
  # `timeout` signals the script's whole process group, so the script's own cleanup runs and its
  # children go with it. Returns [output, succeeded, timed out].
  SHELL = lambda do |*command, env: {}|
    limit = LIMITS.fetch(command.first).to_i
    out, status = Bundler.with_unbundled_env { Open3.capture2e(env, "timeout", "--kill-after=30", limit.to_s, *command, chdir: Rails.root.to_s) }
    [ out.lines.reject { it.include?("http2: server") || it.start_with?("direnv:") }.join, status.success?, [ 124, 137 ].include?(status.exitstatus) ]
  end

  # Remove what a dead run left on the worker machine.
  CLEANUP = ->(record) { SHELL.("worker/cleanup", record) if record }

  def initialize(project:, dry: false, push: false, max: 2, repairs: 1, shell: SHELL, cleanup: CLEANUP, pulls: nil, update: nil, close: nil, out: $stdout)
    @settings = project
    @project = project.name
    # Which repo every script works on, and where they keep their records: said here, once.
    @env = { "HARNESS_REPO" => "#{project.owner}/#{project.repo}", "HARNESS_DATA" => DataDir.path.to_s }
    @dry, @push, @max, @repairs_left, @shell, @cleanup, @out = dry, push, max, repairs, shell, cleanup, out
    @pulls = pulls || -> { HarnessPulls.fetch(GithubApp.new, owner: @settings.owner, repo: @settings.repo) }
    @update = update || ->(pull) { HarnessPulls.update(GithubApp.new, owner: @settings.owner, repo: @settings.repo, pull:) }
    @close = close || ->(pull) { HarnessPulls.close(GithubApp.new, owner: @settings.owner, repo: @settings.repo, pull:) }
    @worked = []
    @not_closed = [] # gems whose older pull request should have been closed and wasn't
  end

  # The decisions this job started work on. A decision to attempt or refresh that isn't here was
  # never reached: the job's allowance for the project was used up, or the job stopped first.
  attr_reader :worked

  def call
    return say("stopped: #{KillSwitch.reason}. Nothing will run until bin/rails harness:resume.") if KillSwitch.on?

    # 0. Clear away any run that died, so its work can be decided on like any other.
    Run.reconcile(cleanup: @cleanup).each { say "#{it.record} died (#{it.work_items.map(&:title).join(", ")}); its work is back to #{it.was}" }

    if (holder = Run.live.find_by(project: @project))
      return say("#{holder.record} is working on #{@project} until #{holder.lease_expires_at.utc.iso8601} at the latest. Nothing to do until then.")
    end

    # 1. Detect, and record what was found.
    output, ok, timed_out = @shell.("playbooks/gems/detect", env: @env)
    @detection_path = output[/^-> (\S+)$/, 1]
    raise "detection was killed at its time limit of #{LIMITS.fetch("playbooks/gems/detect").to_i / 60} minutes. #{output.lines.last(3).join.strip.presence || "It printed nothing."}" if timed_out
    raise "detection failed: #{output.strip.presence || "it printed nothing"}" unless ok && @detection_path
    detection = JSON.parse(Rails.root.join(@detection_path).read)
    WorkItem.import_detection(detection)
    say output.lines.first

    # 2. What has already been done: the harness's pull requests, read from GitHub, and its runs.
    pulls = @pulls.call
    WorkItem.sync_pulls(@project, pulls)

    # 3. Decide.
    decisions = Decide.call(candidates: detection["candidates"], pulls:, ledger: Run.history(@project), allowance: @max)
    say "#{pulls.count { it[:state] == "open" }} harness pull request(s) open, of #{pulls.size} ever"
    decisions.each { say format("  %-8s %-34s %s", it.action, it.names.join(" + "), it.reason) }
    # An open pull request for work the detector no longer finds can't be refreshed: there's nothing to redo.
    detected = detection["candidates"].map { it["key"] }
    closing = decisions.select { it.action == :close }.map(&:pull)
    pulls.select { it[:state] == "open" && (it[:keys] - detected).any? && !closing.include?(it[:number]) }
         .each { say "  note     ##{it[:number]} answers work that's no longer detected (#{(it[:keys] - detected).join(", ")}); a person should close it" }
    return decisions if @dry

    # 4. Close what main has overtaken, and bring up to date what it moved past without
    # affecting. Each is a request to GitHub and no container, so it isn't counted as work: the
    # allowance below is for what's left.
    decisions.select { %i[close update].include?(it.action) }.each do |decision|
      break say("stopped: #{KillSwitch.reason}") if KillSwitch.on?
      @worked << decision
      pull = pulls.find { it[:number] == decision.pull }
      decision.action == :close ? close(decision, pull) : bring_up_to_date(decision, pull)
    end

    # 5. Do the work, a bounded amount of it.
    decisions.select { %i[refresh attempt].include?(it.action) }.first(@max).each do |decision|
      break say("stopped: #{KillSwitch.reason}") if KillSwitch.on? # it may have been set while the last piece ran
      # Never two pull requests for one gem: the newer version waits until the older one is closed.
      if (decision.names & @not_closed).any?
        decision.action, decision.reason = :wait, "the pull request for its older version wasn't closed, so this waits"
        next say("  #{decision.names.join(" + ")}: #{decision.reason}")
      end
      @worked << decision
      work(decision)
    end
    WorkItem.sync_pulls(@project, @pulls.call) if @push # so new pull requests show on their work
    decisions
  rescue BaseBroken => e
    say "main is already failing its checks (#{e.message}). Stopping: nothing can be proposed until that's fixed."
    decisions
  rescue Run::Busy => e
    say "another run has this project: #{e.message}. Stopping."
    decisions
  rescue Budget::Over => e
    say "out of budget: #{e.message}. Stopping."
    decisions
  end

  private

  def say(*lines) = @out.puts(*lines)

  # One script, as one step of a run: renew the lease to cover it, and tell it the run's name.
  def step(run, *command)
    limit = LIMITS.fetch(command.first)
    run.renew(limit + LEASE_MARGIN)
    run.log("step", "#{command.join(" ")} (limit #{limit.to_i / 60} minutes)")
    started = Time.current
    @shell.(*command, env: @env.merge("HARNESS_RUN_ID" => run.record, "RUN_BUDGET" => run.budget_usd.to_s)).tap do |_, ok, timed_out|
      how = timed_out ? "killed at its time limit" : (ok ? "ended normally" : "ended with an error")
      run.log("step_ended", "#{command.first} #{how} after #{(Time.current - started).round} s")
    end
  end

  # Close an open pull request that main, or a newer version, has overtaken.
  def close(decision, pull)
    return say("  ##{decision.pull} would be closed; nothing is changed on GitHub without push") unless @push

    result, detail = @close.call(decision.newer ? pull.merge(newer: decision.newer) : pull)
    return say("  ##{decision.pull} closed: #{decision.newer ? "a newer version is out (#{decision.newer.join(", ")})" : "main already has what it proposes"}") if result == :closed
    not_closed(decision, "##{decision.pull} wasn't closed: #{detail}")
  rescue StandardError => e # GitHub refusing one request shouldn't cost the project its turn
    not_closed(decision, "##{decision.pull} couldn't be closed: #{e.message}")
  end

  def not_closed(decision, why)
    @not_closed.concat(decision.names) if decision.newer
    decision.reason = why
    say "  #{why}"
  end

  # Merge main into an open pull request's branch, in place of redoing its work. If it turns
  # out not to merge cleanly, main's changes mattered after all, and it becomes a refresh.
  def bring_up_to_date(decision, pull)
    return say("  ##{decision.pull} would be brought up to date; nothing is pushed without push") unless @push

    result, detail = @update.call(pull)
    case result
    when :updated then say "  ##{decision.pull} brought up to date with main at #{pull[:main].to_s[0, 7]}: its branch is now at #{detail.to_s[0, 7]}"
    when :conflict
      decision.action = :refresh
      decision.reason = "##{decision.pull} no longer merges cleanly with main; doing it again on the new main"
      say "  ##{decision.pull} no longer merges cleanly with main, so it will be done again"
    else
      decision.reason = "##{decision.pull} wasn't brought up to date: #{detail}"
      say "  #{decision.reason}"
    end
  rescue StandardError => e # GitHub refusing one request shouldn't cost the project its turn
    decision.reason = "##{decision.pull} couldn't be brought up to date: #{e.message}"
    say "  #{decision.reason}"
  end

  # One piece of work, from a running row to an outcome.
  def work(decision)
    refreshing = decision.action == :refresh
    was = refreshing ? "in_review" : "queued"
    failed = refreshing ? "refresh_failed" : nil
    items = WorkItem.where(key: decision.keys).to_a
    say "", "== #{decision.names.join(" + ")}#{" (refreshing ##{decision.pull})" if refreshing}"

    run = Run.start(decision.action.to_s, items, was:, lease: LEASE_MARGIN)
    output, _, timed_out = step(run, "playbooks/gems/attempt", @detection_path, *("--batch" if decision.batch), *decision.names)
    say output
    return run.finish("timed_out", detail: output) if timed_out
    outcome = output[/^#{Regexp.escape(run.record)}\s+(\w+)/, 1]
    return run.finish(failed || "refused", detail: output) unless outcome # the plan refused it before a container started

    if outcome == "base_broken"
      run.finish("base_broken", detail: output)
      raise BaseBroken, run.record
    end
    return run.finish(failed || "not_moved", detail: output) if outcome == "not_moved"

    # A batch is never repaired: a model's change among twenty gems is no longer routine. The
    # gems it held are tried one at a time instead, which is what "batch_broke" tells the next
    # decision. Redoing an open batch with nothing new in it is a refresh like any other.
    if outcome == "broke" && decision.batch
      say "  the batch broke a check; no model repairs a batch"
      return run.finish("refresh_failed", detail: output) if refreshing && decision.added.blank?

      run.finish("batch_broke", detail: output)
      # The gems a redo was bringing in were never in the pull request, so they aren't in review.
      added = decision.candidates.select { decision.added.to_a.include?(it["name"]) }.map { it["key"] }
      return items.select { added.include?(it.key) }.each { it.update!(state: "queued") }
    end

    if outcome == "broke"
      if @repairs_left.zero?
        say "  broke a check; the repair allowance for this run is used up, so it's parked"
        return run.finish(failed || "broke", detail: output)
      end
      # An agent costs money. Ask before spending: is there room for the most it could spend?
      allowance = @settings.run_budget_usd
      if (refusal = Budget.refusal(@settings, allowance))
        say "  broke a check; not repairing it: #{refusal}"
        return run.finish("over_budget", detail: "#{output}\n#{refusal}")
      end
      @repairs_left -= 1
      attempt = run.record
      run.finish("broke", detail: output)
      run = Run.start("repair", items, was:, lease: LEASE_MARGIN, budget_usd: allowance) # checks again, under a lock
      output, _, timed_out = step(run, "playbooks/gems/repair", Run.root.join(attempt).to_s)
      say output
      return run.finish("timed_out", detail: output) if timed_out
      outcome = "repaired"
    end

    output, proposed, timed_out = step(run, "gate/propose", run.record_path.to_s, *(refreshing ? [ "--refresh", decision.pull.to_s ] : []), *(@push ? [ "--push" ] : []))
    say output.lines.grep(/^(title|branch|draft):|^opened |^refreshed |^refusing|^dry run/).join
    return run.finish("timed_out", detail: output) if timed_out
    result = if !proposed then failed || (outcome == "repaired" ? "repair_failed" : "refused")
    elsif !@push then "ready"
    else refreshing ? "refreshed" : "proposed"
    end
    run.finish(result, detail: output)
  end
end

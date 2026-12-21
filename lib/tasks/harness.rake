namespace :harness do
  # Every project, or the one named: PROJECT=shop
  projects = -> { ENV["PROJECT"] ? [ Project.find_by!(name: ENV["PROJECT"]) ] : Project.order(:name).to_a }
  counts = -> { WorkItem.group(:project, :state).count.sort.each { |(project, state), n| puts format("  %-8s %-12s %d", project, state, n) } }

  desc "Run the gem-upgrade job for each project. DRY=1 decides only; PUSH=1 opens pull requests; MAX and REPAIRS bound the work per project"
  task gems: :environment do
    GemUpgradesJob.new.work(project: ENV["PROJECT"], dry: ENV["DRY"].present?, push: ENV["PUSH"].present?,
                            max: Integer(ENV.fetch("MAX") { GemUpgradesJob.setting(:upgrades_per_job) }),
                            repairs: Integer(ENV.fetch("REPAIRS") { GemUpgradesJob.setting(:repairs_per_upgrade) }), out: $stdout)
    counts.()
  end

  desc "Clear away runs that died: remove their containers and put their work back"
  task reconcile: :environment do
    dead = Run.reconcile(cleanup: GemJob::CLEANUP)
    puts dead.empty? ? "no dead runs" : dead.map { "#{it.record} died; #{it.work_items.map(&:title).join(", ")} back to #{it.was}" }
  end

  desc "Stop the harness: no run starts and nothing is pushed until harness:resume"
  task :stop, [ :reason ] => :environment do |_, args|
    KillSwitch.engage(args[:reason])
    puts "stopped: #{KillSwitch.reason}"
  end

  desc "Let the harness work again"
  task resume: :environment do
    KillSwitch.release
    puts "resumed"
  end

  desc "Show each spending limit beside what the runs that could spend have cost"
  task budgets: :environment do
    money = ->(amount, places = 2) { amount ? format("$%.#{places}f", amount) : "-" }
    line = lambda do |name, committed, monthly, per_run, evidence|
      suggested = per_run && Budget.suggested_run_limit(evidence)
      suggests = if !per_run then ""
      elsif suggested then "the runs suggest #{money.(suggested)} for one run"
      else "too few runs to suggest a limit (#{evidence.runs} of #{Budget::MIN_RUNS})"
      end
      puts format("  %-10s this month %s of %s | one run %s | %d runs that could spend, typical %s, dearest %s, %d spent all they were allowed | %s",
                  name, money.(committed), money.(monthly), money.(per_run), evidence.runs, money.(evidence.typical, 4), money.(evidence.dearest, 4), evidence.at_limit, suggests)
    end
    Project.order(:name).each { line.(it.name, Budget.committed(it.name), it.monthly_budget_usd, it.run_budget_usd, Budget.evidence(it.name)) }
    line.("everything", Budget.committed, Budget.total, nil, Budget.evidence)
  end

  desc "Set a project's spending limits, either or both: PROJECT=shop RUN=0.50 MONTH=5"
  task budget: :environment do
    project = Project.find_by!(name: ENV.fetch("PROJECT") { abort "say which project: PROJECT=name" })
    changes = { run_budget_usd: ENV["RUN"], monthly_budget_usd: ENV["MONTH"] }.compact.transform_values { BigDecimal(it) }
    abort "say what to set: RUN=0.50 for one run, MONTH=5 for a month, or both" if changes.empty?
    was = project.slice(*changes.keys)
    project.update!(changes)
    changes.each_key { puts format("%s %s: $%.2f, was $%.2f", project.name, it == :run_budget_usd ? "limit for one run" : "limit for a month", project[it], was[it.to_s]) }
  end

  desc "Set what a project is called on pages read without signing in: PROJECT=shop NAME=\"the shop\""
  task public_name: :environment do
    project = Project.find_by!(name: ENV.fetch("PROJECT") { abort "say which project: PROJECT=name" })
    project.update!(public_name: ENV.fetch("NAME") { abort "say what visitors should see: NAME=\"the shop\"" }.strip.presence)
    puts "#{project.name} is shown to visitors as #{Project.shown_to_visitors(project.name).inspect}"
  end

  # The checks need the GitHub App's credentials, which only the role that does the work holds.
  no_app = -> { abort "the GitHub App's credentials aren't set here (HARNESS_GITHUB_APP_ID and its key). Deployed, run this in the job role: the web role holds no credentials" }
  report = ->(enrolment) { enrolment.checks.each { puts format("  %-5s %-13s %s", it.ok ? "ok" : "FAIL", it.name, it.detail) } }
  limits = ->(project) { format("$%.2f for one run, $%.2f for a month", project.run_budget_usd, project.monthly_budget_usd) }

  desc "Enrol a repo for the harness to work on, or change one already enrolled: REPO=owner/name [RUN=0.50] [MONTH=5]"
  task enrol: :environment do
    enrolment = Enrolment.new(ENV.fetch("REPO") { abort "say which repo: REPO=owner/name" })
    was = Project.exists?(name: enrolment.name)
    project = enrolment.call(run_budget_usd: ENV["RUN"]&.then { BigDecimal(it) }, monthly_budget_usd: ENV["MONTH"]&.then { BigDecimal(it) })
    puts enrolment.full_name
    report.(enrolment)
    abort "#{was ? "still enrolled, with nothing changed" : "not enrolled"}: fix what failed and run this again" unless project
    puts "#{was ? "already enrolled" : "enrolled"} as #{project.name}: #{limits.(project)}"
  rescue ArgumentError => e
    abort e.message
  rescue KeyError
    no_app.()
  end

  desc "List the enrolled projects, with their limits and whether the harness can still work on each"
  task projects: :environment do
    puts "no projects are enrolled: bin/rails harness:enrol REPO=owner/name" if Project.none?
    Project.order(:name).each do |project|
      puts "#{project.name} (#{project.owner}/#{project.repo}): #{limits.(project)}"
      report.(Enrolment.new("#{project.owner}/#{project.repo}"))
    end
  rescue KeyError
    no_app.()
  end

  desc "Stop working on a project: PROJECT=name. Its runs, work and pull requests are kept"
  task unenrol: :environment do
    project = Project.find_by(name: ENV.fetch("PROJECT") { abort "say which project: PROJECT=name" }) or abort "no project is called #{ENV["PROJECT"]}"
    abort "#{project.name} has a run in progress: wait for it to end, or stop the harness first" if Run.live.exists?(project: project.name)
    project.destroy!
    open = WorkItem.where(project: project.name, state: "in_review").count
    puts "#{project.name} is no longer enrolled. Its runs and work are kept#{", and its #{open} open pull request(s) are left as they are on GitHub" if open.positive?}."
  end

  desc "Make an account for the pages, or give one a new password and sign it out everywhere: EMAIL=you@example.com"
  task user: :environment do
    user, password = User.issue(ENV.fetch("EMAIL") { abort "say whose: EMAIL=you@example.com" })
    puts "#{user.email_address} can sign in with this password. It is shown once and kept nowhere:", "  #{password}"
  rescue ActiveRecord::RecordInvalid => e
    abort e.record.errors.full_messages.to_sentence
  end

  desc "List the accounts, and where each is signed in"
  task users: :environment do
    puts "no accounts: bin/rails harness:user EMAIL=you@example.com" if User.none?
    User.order(:email_address).each do |user|
      live = user.sessions.current.order(:created_at)
      puts "#{user.email_address}: #{live.empty? ? "not signed in" : "signed in from #{live.map { "#{it.ip_address} since #{it.created_at.utc.strftime("%Y-%m-%d")}" }.join(", ")}"}"
    end
  end

  desc "Remove an account and sign it out: EMAIL=you@example.com"
  task remove_user: :environment do
    user = User.find_by(email_address: ENV.fetch("EMAIL") { abort "say whose: EMAIL=you@example.com" }.strip.downcase) or abort "no account for #{ENV["EMAIL"]}"
    user.destroy!
    puts "#{user.email_address} can no longer sign in"
  end

  desc "Read how CI went on what the harness pushed, going back as far as DAYS (default: everything)"
  task ci: :environment do
    results = CiResults.new
    puts "#{results.fill_in} older runs matched to the commit they pushed"
    since = ENV["DAYS"] ? Integer(ENV["DAYS"]).days : 10.years
    results.call(wait: since).each { puts it }
    puts Run.where.not(pushed_commit: nil).group(:ci_state).count.map { |state, n| "#{state || "not asked"}: #{n}" }.sort
  end

  desc "Read what became of the harness's pull requests, for the Track record page"
  task track: :environment do
    TrackRecord.new.call.each { puts it }
    puts "#{Proposal.count} pull requests: #{Proposal.group(:state).count.map { |state, n| "#{n} #{state}" }.join(", ")}"
  end

  desc "Read the harness's pull requests from GitHub and move work items to match"
  task sync: :environment do
    require Rails.root.join("gate/github_app")
    require Rails.root.join("gate/pulls")
    projects.().each do |project|
      pulls = HarnessPulls.fetch(GithubApp.new, owner: project.owner, repo: project.repo)
      puts "#{project.name}: #{pulls.size} harness pull requests, answering #{WorkItem.sync_pulls(project.name, pulls)} pieces of work"
    end
    counts.()
  end

  desc "Fill the sample database from samples/, after emptying it: what the pages under /samples show"
  task samples: :environment do
    real = ApplicationRecord.connection.current_database
    ApplicationRecord.connected_to(shard: :samples) do
      connection = ApplicationRecord.connection
      abort "The sample database is the real one (#{real}): nothing was emptied" if connection.current_database == real

      Current.sample = true # a sample run's files are in samples/runs
      ApplicationRecord.transaction do
        # Numbering starts again too, so a sample keeps its address each time: /samples/work/2 is a link someone may have kept.
        tables = connection.tables - %w[schema_migrations ar_internal_metadata]
        connection.execute("TRUNCATE TABLE #{tables.map { connection.quote_table_name(it) }.join(", ")} RESTART IDENTITY CASCADE")
        load Rails.root.join("samples/shop.rb")
      end
      puts "#{connection.current_database}: #{Project.count} project, #{WorkItem.count} pieces of work, #{Run.count} runs, #{RunEvent.count} events"
    end
  end
end

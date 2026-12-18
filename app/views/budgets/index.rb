# frozen_string_literal: true

# Each spending limit beside the evidence for it: what the runs that could spend have cost.
class Views::Budgets::Index < Views::Base
  CELL = "px-3 py-2"

  def initialize(projects:)
    @projects = projects
  end

  def view_template
    page_header("Budgets") { a(href: work_path, class: "underline") { "all work" } }

    table(class: "mb-6 w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm") do
      thead do
        tr(class: "border-b border-line text-left text-muted") do
          [ "", "This month", "Limit for one run", "Runs that could spend", "Typical", "Dearest", "What the runs suggest" ].each { |heading| th(class: "#{CELL} font-medium") { heading } }
        end
      end
      tbody do
        @projects.each { project(it) }
        row("Everything", Budget.committed, Budget.total, nil, Budget.evidence)
      end
    end

    notes
  end

  private

  def project(project)
    row(project.name, Budget.committed(project.name), project.monthly_budget_usd, project.run_budget_usd, Budget.evidence(project.name))
  end

  def row(name, committed, monthly, per_run, evidence)
    tr(class: "border-b border-line align-top last:border-b-0") do
      td(class: "#{CELL} font-medium") { name }
      td(class: CELL) do
        plain "#{money(committed)} of #{money(monthly)}"
        div(class: "text-muted") { "the limit pays for #{(monthly / per_run).floor} runs that spend all they may" } if per_run&.positive?
      end
      td(class: CELL) { per_run ? money(per_run) : "—" }
      td(class: CELL) do
        plain evidence.runs.to_s
        div(class: "text-alert-ink") { "#{evidence.at_limit} spent all they were allowed" } if evidence.at_limit.positive?
      end
      td(class: CELL) { evidence.typical ? money(evidence.typical, 4) : "—" }
      td(class: CELL) { evidence.dearest ? money(evidence.dearest, 4) : "—" }
      td(class: "#{CELL} text-muted") { suggestion(per_run, evidence) }
    end
  end

  def suggestion(per_run, evidence)
    return "—" unless per_run

    suggested = Budget.suggested_run_limit(evidence)
    return "Too few runs to say: #{evidence.runs} of the #{Budget::MIN_RUNS} it takes." unless suggested
    return "#{money(suggested)} for one run, which is the limit now." if suggested == per_run

    "#{money(suggested)} for one run: #{Budget::MARGIN} times the dearest, rounded up."
  end

  def notes
    div(class: "max-w-3xl space-y-2 text-sm text-muted") do
      p { "A run that uses no model costs nothing and isn't counted here. A run that may spend reserves its whole limit when it starts, against its project's month and against everything's, and is refused if either has no room." }
      p { "The limits are set by whoever runs the harness and never change by themselves. The suggestion is only arithmetic on what runs have cost: enough room that an ordinary run never meets its limit, and little enough that one gone wrong meets it soon. A month's limit is a decision about how much going wrong is worth paying for." }
      p do
        plain "To change a project's limits: "
        code { "bin/rails harness:budget PROJECT=name RUN=0.50 MONTH=5" }
        plain ". The limit for everything is "
        code { "monthly_budget_usd" }
        plain " in "
        code { "config/harness.yml" }
        plain "."
      end
    end
  end

  def money(amount, places = 2) = Kernel.format("$%.#{places}f", amount)
end

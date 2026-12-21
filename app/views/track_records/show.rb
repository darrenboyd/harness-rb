# frozen_string_literal: true

# The record's page: what is kept, then how the harness's pull requests turned out: the two rates,
# and each pull request behind them.
class Views::TrackRecords::Show < Views::Base
  include Phlex::Rails::Helpers::ButtonTo
  include Phlex::Rails::Helpers::FormAuthenticityToken

  CELL = "px-3 py-2"
  TABLE = "mb-6 w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm"
  MIN = 10 # fewer than this and a percentage says more than is known

  def initialize(proposals:, kept: {}, notice: nil, alert: nil)
    @proposals, @kept, @notice, @alert = proposals, kept, notice, alert
  end

  def view_template
    render Components::PartIntro.new(:record) do
      plain "Every part writes down what it did as it goes, and these pages read it back. Later the record adds what GitHub's CI said, and whether each pull request was merged, edited or undone. " \
            "That last part answers the question that matters: has this kind of work earned less supervision?"
    end
    kept
    h2(class: "mb-2 text-sm font-semibold") { "How its pull requests turned out" }
    p(class: "mb-6 rounded-lg bg-notice px-3 py-2 text-sm text-notice-ink") { @notice } if @notice
    p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { @alert } if @alert
    return p(class: "text-muted") { "Nothing read yet. It is read every hour, or by bin/rails harness:track." } if @proposals.empty?

    rates
    notes
    list
  end

  private

  def kept
    h2(class: "mb-2 text-sm font-semibold") { "What is kept" }
    table(class: "#{TABLE} max-w-3xl") do
      tbody do
        kept_row(@kept[:jobs], "jobs", dispatcher_path, "what started each, and what was decided for every finding and why, including the decision to do nothing")
        kept_row(@kept[:runs], "runs", worker_path, "the plan, the diff, the checks before and after, what a model did and cost, and which version of the rules it ran under")
        kept_row(@kept[:events], "events", nil, "each step of each run, in order, with what a model did in between")
        kept_row(@kept[:pulls], "pull requests", nil, "what became of each: below")
      end
    end
  end

  def kept_row(count, name, path, holds)
    tr(class: "border-b border-line last:border-b-0") do
      td(class: "#{CELL} w-16 text-right font-medium") { count.to_i.to_s }
      td(class: "#{CELL} w-32 font-medium") { path ? a(href: path, class: "text-active-ink underline") { name } : plain(name) }
      td(class: "#{CELL} text-muted") { holds }
    end
  end

  def rates
    table(class: TABLE) do
      thead do
        tr(class: "border-b border-line text-left text-muted") do
          [ "", "Merged unchanged", "Edited, then merged", "Closed by a person", "Caused a problem" ].each { |heading| th(class: "#{CELL} font-medium") { heading } }
        end
      end
      TrackRecord.tables(@proposals).each do |heading, rows|
        tbody do
          tr(class: "border-b border-line bg-canvas") { th(colspan: 5, class: "#{CELL} text-left text-xs font-medium text-muted") { heading } }
          rows.each { rate_row(it, project: heading == "By project") }
        end
      end
    end
  end

  def rate_row(row, project: false)
    tr(class: "border-b border-line align-top last:border-b-0") do
      td(class: "#{CELL} font-medium") { project ? project_name(row.name) : row.name }
      td(class: CELL) do
        plain rate(row.unchanged, row.decided_known)
        div(class: "text-muted") { "#{row.unknown} more not known" } if row.unknown.positive?
      end
      td(class: CELL) { row.edited.to_s }
      td(class: CELL) { row.closed.to_s }
      td(class: CELL) { rate(row.problems, row.merged) }
    end
  end

  def rate(part, whole)
    return "—" if whole.zero?
    "#{part} of #{whole}#{" (#{(100.0 * part / whole).round}%)" if whole >= MIN}"
  end

  def notes
    div(class: "mb-8 max-w-3xl space-y-2 text-sm text-muted") do
      p { "Merged unchanged is out of the pull requests a person decided on: merged, or closed by someone. Rebasing one or merging main into it doesn't count as editing it. One closed because main already had what it proposed isn't counted, whoever closed it." }
      p { "Caused a problem is out of those merged, and is the least it could be. It counts a revert, a gem main has since moved back, and what someone has recorded below. A fix made any other way isn't found unless you record it. One merged lately has had little time to go wrong." }
      p { "Under #{MIN}, only the count is given." }
    end
  end

  def list
    h2(class: "mb-2 text-sm font-semibold") { "Every pull request" }
    table(class: TABLE) { tbody { @proposals.each { proposal_row(it) } } }
  end

  def proposal_row(proposal)
    tr(id: "proposal-#{proposal.id}", class: "border-b border-line align-top last:border-b-0") do
      td(class: "#{CELL} w-20 text-muted") { project_name(proposal.project) }
      td(class: CELL) do
        private_link(proposal.url, "font-medium text-active-ink underline") { "##{proposal.number}" }
        plain " #{proposal.title}"
      end
      td(class: "#{CELL} w-28 text-muted") { [ proposal.tier && "tier #{proposal.tier}", proposal.size ].compact.join(", ") }
      td(class: "#{CELL} w-44 text-muted") do
        plain fate(proposal)
        div { timestamp(proposal.merged_at || proposal.closed_at || proposal.opened_at) }
      end
      td(class: "#{CELL} w-80") { problem(proposal) if proposal.state == "merged" }
    end
  end

  def fate(proposal)
    case proposal.state
    when "open" then "open"
    when "closed" then proposal.overtaken ? "closed, main already had it" : "closed by a person"
    else { true => "edited, then merged", false => "merged unchanged", nil => "merged, edits not known" }[proposal.edited]
    end
  end

  # A visitor is told that there was a problem and how it was found, not what a person wrote.
  FOUND = { "reverted" => "It was reverted", "moved_back" => "Main has since moved the gem back", "person" => "A person recorded a problem" }.freeze

  def problem(proposal)
    if visitor?
      div(class: "rounded bg-alert px-2 py-1 text-alert-ink") { FOUND.fetch(proposal.problem_found_by) } if proposal.problem?
    elsif proposal.problem?
      div(class: "rounded bg-alert px-2 py-1 text-alert-ink") { "#{proposal.problem}#{" (#{proposal.problem_person})" if proposal.problem_person}" }
      return unless acting?

      button_to "It wasn't a problem", proposal_problem_path(proposal), method: :delete, form_class: "mt-1", class: "cursor-pointer text-xs text-muted underline"
    elsif acting?
      details do
        summary(class: "cursor-pointer text-xs text-muted") { proposal.problem_found_by ? "No problem, says #{proposal.problem_person}. Record one" : "Record a problem" }
        form(action: proposal_problem_path(proposal), method: "post", class: "mt-1 flex gap-2") do
          input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
          input(type: "text", name: "problem", required: true, maxlength: 500, placeholder: "What went wrong", aria_label: "What went wrong with ##{proposal.number}", class: "min-w-0 flex-1 rounded-md border border-line bg-surface px-2 py-1")
          button(type: "submit", class: "cursor-pointer rounded-md border border-line px-2 py-1 text-xs font-medium") { "Record" }
        end
      end
    end
  end
end

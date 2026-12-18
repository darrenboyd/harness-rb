# frozen_string_literal: true

# The record of one job: what started it, and each project's turn in order.
class Views::Jobs::Show < Views::Base
  def initialize(job:)
    @job = job
  end

  def view_template
    page_header("Job of #{@job.started_at.to_fs(:long)}") do
      a(href: work_path, class: "underline") { "all work" }
    end
    facts
    p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { @job.problem } if @job.problem
    runs = @job.runs.includes(:work_items).group_by(&:project)
    @job.projects.each { turn(it, runs.fetch(it["name"], [])) }
  end

  private

  def facts
    dl(class: "mb-8 grid grid-cols-[10rem_1fr] gap-x-4 gap-y-1 rounded-lg border border-line bg-surface p-4 text-sm") do
      fact("Started by") { plain "#{@job.started}#{" (dry: it decided, and did nothing)" if @job.dry}" }
      fact("Started") { timestamp(@job.started_at) }
      fact("Ended") { ended }
      fact("Harness") { plain(@job.harness_commit ? @job.harness_commit.sub(/\A(\h{7})\h+/, '\1') : "—") }
    end
  end

  def ended
    case @job.state
    when "finished" then plain "after #{(@job.finished_at - @job.started_at).round} s"
    when "running" then plain "still running"
    else plain "It did not finish: nothing has been heard from it since #{@job.updated_at.to_fs(:long)}. The process running it was stopped."
    end
  end

  def fact(name, &)
    dt(class: "text-muted") { name }
    dd(&)
  end

  def turn(turn, runs)
    section(class: "mb-8") do
      h2(class: "mb-2 text-sm font-semibold") { turn["name"] }
      p(class: "mb-2 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { "Failed: #{turn["error"]}" } if turn["error"]
      decisions(turn["decisions"]) if turn["decisions"].any?
      runs_made(runs) if runs.any?
      details(class: "text-sm") do
        summary(class: "cursor-pointer text-muted") { "Everything it said (#{turn["lines"].size} lines#{", cut short" if turn["cut"]})" }
        pre(class: "mt-2 max-h-96 overflow-auto rounded-lg border border-line bg-surface p-3 text-xs") { turn["lines"].join("\n") }
      end
    end
  end

  def decisions(decisions)
    table(class: "mb-2 w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm") do
      tbody do
        decisions.each do |decision|
          tr(class: "border-b border-line last:border-b-0") do
            td(class: "w-24 px-3 py-2 font-medium") { decision["action"] }
            td(class: "w-64 px-3 py-2") { decision["gems"].join(" + ") }
            td(class: "px-3 py-2 text-muted") do
              plain decision["reason"]
              div(class: "text-alert-ink") { "Not reached in this job: it stopped, or used up its allowance for the project, first." } if decision["reached"] == false
            end
          end
        end
      end
    end
  end

  def runs_made(runs)
    p(class: "mb-2 text-sm text-muted") do
      plain "Runs: "
      runs.each_with_index do |run, i|
        plain ", " if i.positive?
        a(href: run_path(run), class: "font-medium text-active-ink underline") { "#{run.record} #{run.outcome&.tr("_", " ") || "running"}" }
        plain " (#{run.work_items.map(&:title).join(", ")})"
      end
    end
  end
end

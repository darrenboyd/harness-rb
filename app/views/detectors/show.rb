# frozen_string_literal: true

# The detector's page: for each project, when it last looked and the facts it gathered about
# each thing it found. What was decided about them is not here: that is the dispatcher's.
class Views::Detectors::Show < Views::Base
  CELL = "px-3 py-2"
  GROUPS = { "default" => "runtime" }.freeze # bundler's name for gems every environment loads

  def initialize(findings:)
    @findings = findings
  end

  def view_template
    render Components::PartIntro.new(:detector) do
      plain "For gem upgrades it is plain code with no model. In a sealed container, on a fresh copy of the project, it asks bundler what is behind and what can move, " \
            "checks the lockfile against known advisories, and gives each finding a tier from 0 (safest) to 3 (a person should do it). " \
            "It hands the dispatcher facts, and changes nothing."
    end
    return p(class: "text-muted") { "No project is enrolled yet." } if @findings.empty?

    @findings.each { project(it) }
  end

  private

  def project(looked)
    section(class: "mb-8") do
      h2(class: "mb-2 flex items-baseline gap-2 text-sm font-semibold") do
        plain project_name(looked.project)
        span(class: "font-normal text-muted") do
          plain "#{looked.items.size} found, last looked "
          timestamp(looked.at)
        end
      end
      p(class: "mb-2 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { "The last job's turn here failed#{": #{looked.error.lines.first.to_s.strip}" unless visitor?}" } if looked.error
      next p(class: "text-sm text-muted") { "Nothing found." } if looked.items.empty?

      table(class: "w-full border-collapse overflow-hidden rounded-lg border border-line bg-surface text-sm") do
        thead do
          tr(class: "border-b border-line text-left text-muted") do
            [ "Found", "How far", "Used in", "Released", "Tier, and why", "Now" ].each { |heading| th(class: "#{CELL} font-medium") { heading } }
          end
        end
        tbody { looked.items.each { row(it) } }
      end
    end
  end

  def row(item)
    facts = item.facts
    tr(class: "border-b border-line align-top last:border-b-0") do
      td(class: "#{CELL} font-medium") do
        a(href: work_item_path(item), class: "underline") { item.title }
        Array(facts["advisories"]).each { |advisory| div(class: "font-normal text-alert-ink") { "#{advisory["id"]}: #{advisory["title"]}" } }
        div(class: "font-normal text-muted") { "moves with #{(facts["family"].split("+") - [ facts["name"] ]).join(", ")}" } if facts["family"]
      end
      td(class: "#{CELL} text-muted") { facts["distance"] }
      td(class: "#{CELL} text-muted") do
        plain Array(facts["groups"]).map { GROUPS.fetch(it, it) }.join(", ")
        div { facts["direct"] ? "named in the Gemfile" : "needed by another gem" } unless facts["direct"].nil?
      end
      td(class: "#{CELL} text-muted") { facts["target_age_days"] ? "#{facts["target_age_days"]} days ago" : "—" }
      td(class: "#{CELL} text-muted") do
        span(class: "font-medium text-ink") { "tier #{item.tier}" } if item.tier
        div { Array(facts["tier_reasons"]).join("; ") }
      end
      td(class: CELL) { render Components::StateBadge.new(item.state) }
    end
  end
end

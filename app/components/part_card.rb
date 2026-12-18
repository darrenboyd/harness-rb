# frozen_string_literal: true

# One part of the map, as a card that links to where its detail is: its name, what it is for,
# its latest news, and the one thing it must never do.
#
#   render Components::PartCard.new(part, href: work_path)   # part is an Overview::Part
class Components::PartCard < Components::Base
  def initialize(part, href:)
    @part, @href = part, href
  end

  def view_template
    a(href: @href, class: "flex flex-1 flex-col rounded-lg border border-line bg-surface p-3 text-sm hover:border-ink") do
      div(class: "text-xs font-semibold tracking-wide uppercase") { @part.name }
      div(class: "mb-3 text-muted") { @part.does }
      ul(class: "mb-3 grow space-y-1 font-medium") do
        @part.facts.each { |fact| li { fact } }
        li(class: "font-normal text-muted") { seen }
      end
      div(class: "border-t border-line pt-2 text-xs text-muted") { "Must never #{@part.never}" }
    end
  end

  private

  def seen
    return plain("nothing yet") unless @part.at

    plain "#{@part.seen} "
    timestamp(@part.at)
  end
end

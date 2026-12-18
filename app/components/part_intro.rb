# frozen_string_literal: true

# The top of a page about one part of the map: its name, what it is for, the one thing it must
# never do, and a few sentences on how it does its work.
#
#   render Components::PartIntro.new(:detector) { "It is plain code..." }
class Components::PartIntro < Components::Base
  def initialize(key)
    @name, @does, @never = Overview::PARTS.fetch(key)
  end

  def view_template(&)
    page_header(@name) { a(href: root_path, class: "underline") { "the map" } }
    div(class: "mb-8 max-w-3xl space-y-2 text-sm") do
      p do
        span(class: "font-medium") { "#{@does}." }
        plain " Must never #{@never}."
      end
      p(class: "text-muted", &)
    end
  end
end

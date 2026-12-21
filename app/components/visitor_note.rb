# frozen_string_literal: true

# What a person who hasn't signed in is told at the top of every page: what they are looking at,
# what has been kept from them and why, and where to read how it is built.
#
#   render Components::VisitorNote.new(about: "https://example.com/the-guide")
#
# The link is left out when there is nowhere to send them.
class Components::VisitorNote < Components::Base
  def initialize(about: nil)
    @about = about.presence
  end

  def view_template
    aside(class: "border-b border-line bg-active text-sm text-active-ink") do
      div(class: "mx-auto max-w-6xl space-y-1 px-4 py-3") do
        p do
          span(class: "font-medium") { "You are reading a working harness, live. " }
          plain "It lets AI agents upgrade the gems in real apps while nobody watches, checks what they did, and proposes it as a pull request for a person to merge. "
          plain "You can read everything here, and nothing you do changes anything."
        end
        p do
          plain "The apps are private, so they appear under other names, and links to their code, the output of their tests and anything a person typed are left out. "
          a(href: sample_root_path, class: "font-medium underline") { "The samples show all of it" }
          plain "."
          if @about
            plain " "
            a(href: @about, class: "font-medium underline", rel: "noopener") { "How it is built" }
          end
        end
      end
    end
  end
end

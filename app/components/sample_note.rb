# frozen_string_literal: true

# What anyone reading the samples is told at the top of every page: that none of it happened,
# what it is there to show, and the way back to the harness that is real.
#
#   render Components::SampleNote.new
class Components::SampleNote < Components::Base
  def view_template
    aside(class: "border-b border-line bg-notice text-sm text-notice-ink") do
      div(class: "mx-auto max-w-6xl space-y-1 px-4 py-3") do
        p do
          span(class: "font-medium") { "These are samples. " }
          plain "The app, its pull requests and everything said here were written by hand, shaped like what the harness really records. No model ran and no repository was changed."
        end
        p do
          plain "They are here because the real harness works on private apps, and so keeps back a run's diff, its test output and what the model did. Here you can open all of it. "
          a(href: "/", class: "font-medium underline") { "Back to the real harness" }
          plain "."
        end
      end
    end
  end
end

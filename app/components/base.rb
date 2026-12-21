# frozen_string_literal: true

class Components::Base < Phlex::HTML
  include Phlex::Rails::Helpers::Routes
  include Phlex::Rails::Helpers::LinkTo
  include Phlex::Rails::Helpers::TimeAgoInWords

  if Rails.env.development?
    def before_template
      comment { "Before #{self.class.name}" }
      super
    end
  end

  # A relative time ("3 hours ago") with the exact time on hover, or a dash.
  def timestamp(at)
    return plain("—") if at.nil?

    time(datetime: at.iso8601, title: at.to_fs(:long)) { "#{time_ago_in_words(at)} ago" }
  end

  # Someone reading without having signed in. They are shown no real project name, no link out
  # of these pages, no button, and nothing a person typed.
  # Among the samples nothing is private, so nobody there is a visitor.
  def visitor? = Current.user.nil? && !Current.sample

  # Someone who may press a button: signed in, and not among the samples, where nothing can be done.
  def acting? = Current.user.present? && !Current.sample

  # A project's name: its own for a person, its public one for a visitor.
  def project_name(name) = visitor? ? Project.shown_to_visitors(name) : name

  # A link only a person may follow: a run, a job, a pull request. A visitor gets the words, and
  # so does anyone when there is nowhere to go: a sample's pull request is on no site.
  def private_link(href, classes, &)
    visitor? || href.blank? ? span(&) : a(href:, class: classes, &)
  end

  def page_header(title, &actions)
    div(class: "mb-6 flex items-center justify-between gap-4") do
      h1(class: "min-w-0 text-2xl font-semibold") { title }
      div(class: "flex items-center gap-2 text-sm text-muted", &actions) if actions
    end
  end
end

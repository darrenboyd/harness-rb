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

  def page_header(title, &actions)
    div(class: "mb-6 flex items-center justify-between gap-4") do
      h1(class: "min-w-0 text-2xl font-semibold") { title }
      div(class: "flex items-center gap-2 text-sm text-muted", &actions) if actions
    end
  end
end

# frozen_string_literal: true

class Views::Layouts::Application < Views::Base
  include Phlex::Rails::Layout
  include Phlex::Rails::Helpers::ButtonTo

  def view_template
    doctype
    html(class: "h-full") do
      head do
        title { "Harness" }
        meta(name: "viewport", content: "width=device-width,initial-scale=1")
        csrf_meta_tags
        csp_meta_tag
        stylesheet_link_tag(:app, "data-turbo-track": "reload")
        javascript_importmap_tags
      end

      body(class: "min-h-full bg-canvas text-ink antialiased") do
        header(class: "border-b border-line bg-surface") do
          div(class: "mx-auto flex max-w-6xl items-center justify-between px-4 py-3") do
            nav(class: "flex items-baseline gap-4 text-sm") do
              a(href: root_path, class: "text-base font-semibold") { "Harness" }
              { "Detector" => detector_path, "Dispatcher" => dispatcher_path, "Worker" => worker_path, "Gate" => gate_path, "Record" => track_record_path,
                "All work" => work_path }.each do |name, path|
                a(href: path, class: "text-muted hover:text-ink") { name }
              end
              a(href: budgets_path, class: "text-muted hover:text-ink") { "Budgets" } if Current.user
            end
            if Current.sample
              a(href: "/", class: "text-sm text-muted underline") { "The real harness" }
            elsif Current.user
              div(class: "flex items-center gap-3 text-sm text-muted") do
                a(href: sample_root_path, class: "underline") { "Samples" }
                span { Current.user.email_address }
                button_to "Sign out", session_path, method: :delete, class: "cursor-pointer underline"
              end
            else
              a(href: new_session_path, class: "text-sm text-muted underline") { "Sign in" }
            end
          end
        end
        render Components::VisitorNote.new(about: ENV["HARNESS_ABOUT_URL"]) if visitor?
        render Components::SampleNote.new if Current.sample
        main(class: "mx-auto max-w-6xl px-4 py-8") { yield }
      end
    end
  end
end

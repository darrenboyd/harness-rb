# frozen_string_literal: true

class Views::Sessions::New < Views::Base
  include Phlex::Rails::Helpers::FormAuthenticityToken

  FIELD = "mt-1 block w-full rounded-md border border-line bg-surface px-3 py-2"

  def initialize(alert: nil, needs_https: false)
    @alert, @needs_https = alert, needs_https
  end

  def view_template
    div(class: "mx-auto max-w-sm") do
      h1(class: "mb-6 text-2xl font-semibold") { "Sign in" }
      p(class: "mb-6 rounded-lg bg-alert px-3 py-2 text-sm text-alert-ink") { @alert } if @alert
      return p(class: "text-sm") { "Signing in needs HTTPS, so that a password never crosses the network in the clear. Open this page at an https:// address." } if @needs_https

      # A plain browser submit, not one Turbo sends in the background: a password manager
      # watches for the first kind to offer to save the password.
      form(action: session_path, method: "post", class: "space-y-4", data: { turbo: "false" }) do
        input(type: "hidden", name: "authenticity_token", value: form_authenticity_token)
        label(class: "block text-sm font-medium") do
          plain "Email address"
          input(type: "email", name: "email_address", required: true, autofocus: true, autocomplete: "username", class: FIELD)
        end
        label(class: "block text-sm font-medium") do
          plain "Password"
          input(type: "password", name: "password", required: true, autocomplete: "current-password", class: FIELD)
        end
        button(type: "submit", class: "cursor-pointer rounded-md bg-ink px-3 py-2 font-medium text-surface") { "Sign in" }
      end

      p(class: "mt-6 text-sm text-muted") { "Accounts are made on the deployment: bin/rails harness:user EMAIL=you@example.com" }
    end
  end
end

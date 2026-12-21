class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  layout -> { Views::Layouts::Application }

  # First, so that everything after it reads the right database.
  around_action :in_world

  # Every page is for a signed-in person. A controller that isn't says so itself.
  before_action :require_sign_in

  # Pages a visitor may read without signing in. Whoever is signed in is still found, so a person
  # sees everything and a visitor sees what Components::Base#visitor? leaves: no real project
  # name, no link out, no button, nothing a person typed. Only pages that read may be named here.
  def self.open_to_visitors(*actions)
    skip_before_action :require_sign_in, only: actions
    before_action :find_session, only: actions
  end

  # Links made while reading the samples stay in the samples: every path begins with /samples.
  def url_options = Current.sample ? super.merge(script_name: "/samples") : super

  private

  # The pages that read also answer under /samples (config/routes.rb), and there they read the
  # sample database: the same tables, holding only what samples/ describes. Nothing the harness
  # works on is in it, so nothing there is private and anyone may read all of it; and nothing
  # that happens there is asked of the real one. Only the path says so, never a parameter, and
  # only a request that reads is answered.
  def in_world(&)
    return yield unless request.path_parameters[:world] == "samples"
    return head(:not_found) unless request.get? || request.head?

    ApplicationRecord.connected_to(shard: :samples) do
      Current.sample = true
      yield
    end
  end

  # Whoever is reading without having signed in, where that matters: not among the samples.
  def visitor? = Current.user.nil? && !Current.sample

  # Whether this request may carry a sign-in: where sign-in needs HTTPS, only one that came over it.
  def may_be_signed_in? = request.ssl? || !Rails.configuration.x.sign_in_needs_https

  def find_session
    return if Current.sample # nobody is signed in to the samples: everyone reads the same
    return unless may_be_signed_in? # over plain HTTP everyone is a visitor, whatever cookie they send

    Current.session = Session.current.includes(:user).find_by(id: cookies.signed[:session_id])
  end

  def require_sign_in
    return if Current.sample || find_session

    session[:return_to] = request.fullpath if request.get? || request.head?
    redirect_to new_session_path
  end

  def sign_in(user)
    Current.session = user.sessions.create!(ip_address: request.remote_ip, user_agent: request.user_agent.to_s[0, 255])
    # Not sent over plain HTTP when the page itself came over HTTPS.
    cookies.signed[:session_id] = { value: Current.session.id, expires: Session::LASTS, httponly: true, same_site: :lax, secure: request.ssl? }
  end

  def sign_out
    Current.session&.destroy
    cookies.delete(:session_id)
  end
end

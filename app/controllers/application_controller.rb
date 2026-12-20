class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  layout -> { Views::Layouts::Application }

  # Every page is for a signed-in person. A controller that isn't says so itself.
  before_action :require_sign_in

  # Pages a visitor may read without signing in. Whoever is signed in is still found, so a person
  # sees everything and a visitor sees what Components::Base#visitor? leaves: no real project
  # name, no link out, no button, nothing a person typed. Only pages that read may be named here.
  def self.open_to_visitors(*actions)
    skip_before_action :require_sign_in, only: actions
    before_action :find_session, only: actions
  end

  private

  def find_session = Current.session = Session.current.includes(:user).find_by(id: cookies.signed[:session_id])

  def require_sign_in
    return if find_session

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

# Signing in and out.
class SessionsController < ApplicationController
  # Counted in this process's memory, so it holds whatever the cache is set to.
  ATTEMPTS = ActiveSupport::Cache::MemoryStore.new

  skip_before_action :require_sign_in, only: %i[new create]
  rate_limit to: 10, within: 3.minutes, only: :create, store: ATTEMPTS,
             with: -> { redirect_to new_session_path, alert: "Too many attempts. Try again in a few minutes." }

  def new
    render Views::Sessions::New.new(alert:)
  end

  # The same answer for a wrong password and an unknown address, and the same time taken.
  def create
    if (user = User.authenticate_by(email_address: params[:email_address].to_s, password: params[:password].to_s))
      back_to = session.delete(:return_to)
      reset_session
      sign_in(user)
      redirect_to back_to || root_path
    else
      redirect_to new_session_path, alert: "That address and password don't match an account."
    end
  end

  def destroy
    sign_out
    reset_session
    redirect_to new_session_path
  end
end

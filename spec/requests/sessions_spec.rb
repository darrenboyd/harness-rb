require "rails_helper"

RSpec.describe "Signing in" do
  include ActiveJob::TestHelper

  let(:password) { "a long enough password" }

  def sign_in(email = "dana@example.com", with: password) = post(session_path, params: { email_address: email, password: with })

  context "when nobody is signed in", :signed_out do
    before { User.create!(email_address: "dana@example.com", password:) }

    it "shows no private page, and sends a reader to sign in and then back to what they asked for" do
      run = Run.create!(record: "a20261214-000000", project: "shop", kind: "attempt", state: "finished", outcome: "proposed", started_at: Time.current, lease_expires_at: Time.current)

      [ budgets_path, run_path(run) ].each do |path|
        get path
        expect(response).to redirect_to(new_session_path)
      end
      sign_in
      expect(response).to redirect_to(run_path(run))
    end

    it "starts no job and retries no work" do
      item = WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", title: "puma", state: "needs_human")

      expect { post jobs_path }.not_to have_enqueued_job
      post retry_work_item_path(item)

      expect(response).to redirect_to(new_session_path)
      expect(item.reload.state).to eq("needs_human")
    end

    it "offers a form a password manager can follow: named fields, sent by the browser itself" do
      get new_session_path

      expect(response.body).to include('data-turbo="false"', 'autocomplete="username"', 'autocomplete="current-password"')
    end

    it "leaves the health check open" do
      get rails_health_check_path
      expect(response).to have_http_status(:ok)
    end

    it "gives the same answer for a wrong password and an unknown address" do
      sign_in(with: "not the password")
      wrong = flash[:alert]
      sign_in("nobody@example.com")

      expect(flash[:alert]).to eq(wrong).and include("don't match")
      get budgets_path
      expect(response).to redirect_to(new_session_path)
    end

    it "takes an address in any case, and shows who is signed in" do
      sign_in(" Dana@Example.com ")
      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("dana@example.com", "Sign out")
    end

    it "stops taking attempts after ten in a few minutes" do
      10.times { sign_in(with: "wrong") }
      sign_in

      expect(flash[:alert]).to include("Too many attempts")
      expect(Session.count).to eq(0)
    end
  end

  it "signs out on the server, so the old cookie is worth nothing" do
    cookie = cookies[:session_id]
    delete session_path
    expect(Session.count).to eq(0)

    cookies[:session_id] = cookie
    get budgets_path
    expect(response).to redirect_to(new_session_path)
  end

  it "is signed out everywhere when the account gets a new password or is removed" do
    _, new_password = User.issue("dana@example.com")
    get budgets_path
    expect(response).to redirect_to(new_session_path)

    sign_in(with: new_password)
    User.sole.destroy!
    get budgets_path
    expect(response).to redirect_to(new_session_path)
  end

  it "doesn't count a sign-in older than thirty days" do
    Session.update_all(created_at: 31.days.ago)
    get budgets_path
    expect(response).to redirect_to(new_session_path)
  end

  it "records who retried work" do
    item = WorkItem.create!(key: "shop:gem:puma:1.0.1", project: "shop", job_type: "gem_upgrade", title: "puma", state: "needs_human", reason: "rspec failed")
    Run.create!(record: "a20261214-000001", project: "shop", kind: "attempt", state: "finished", outcome: "proposed", started_at: Time.current, lease_expires_at: Time.current).work_items << item

    post retry_work_item_path(item)

    expect(item.reload.retries.last).to include("by" => "dana@example.com")
    expect(item.reason).to start_with("dana@example.com asked for another try")
  end

  context "where signing in needs HTTPS", :signed_out do
    before do
      User.create!(email_address: "dana@example.com", password:)
      allow(Rails.configuration.x).to receive(:sign_in_needs_https).and_return(true)
    end

    it "takes no password over plain HTTP, and says why in place of the form" do
      get new_session_path
      expect(response).to have_http_status(:forbidden)
      expect(response.body).to include("Signing in needs HTTPS")
      expect(response.body).not_to include("<form", "password\"")

      sign_in
      expect(response).to have_http_status(:forbidden)
      get budgets_path
      expect(response).to redirect_to(new_session_path)
    end

    it "signs a person in over HTTPS with a cookie marked secure, and doesn't know them over plain HTTP" do
      https!
      sign_in
      expect(response).to redirect_to(root_url)
      expect(response.headers["set-cookie"].to_s).to match(/session_id=[^;]+;.*secure/i)
      get budgets_path
      expect(response).to have_http_status(:ok)

      https!(false)
      get budgets_path
      expect(response).to redirect_to(new_session_path)
      get root_path
      expect(response.body).to include("You are reading a working harness") # a visitor, though the cookie is theirs
    end
  end
end

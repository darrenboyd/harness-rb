require "rails_helper"

RSpec.describe "The record's page" do
  def proposal(number, **with)
    Proposal.create!({ project: "shop", number:, url: "https://example.com/#{number}", title: "Bump uri", state: "merged", edited: false, tier: 1, size: "patch", by_model: false, opened_at: 3.days.ago, merged_at: 1.day.ago }.merge(with))
  end

  it "says what the record is for and how much is kept, and is at /record" do
    proposal(1)
    JobRecord.start(started_by: "schedule")

    get "/record"

    expect(response.body).to include("Shows what happened.", "Must never change anything on GitHub.", "What is kept", %(href="#{dispatcher_path}"),
                                     "How its pull requests turned out", ">Record</a>", ">Gate</a>")
    expect(response.body).to match(%r{>1</td><td[^>]*><a[^>]*>jobs</a>})
  end

  it "gives a count for a few and a percentage for more" do
    9.times { proposal(it + 1) }
    proposal(10, edited: true, size: "major")
    get track_record_path

    expect(response.body).to include("9 of 10 (90%)", "0 of 10 (0%)", "9 of 9<", "edited, then merged", ">Merged unchanged</th>", ">Caused a problem</th>")
  end

  it "lets a person record a problem, with their name, and take it back" do
    merged = proposal(1)
    post proposal_problem_path(merged), params: { problem: "  Broke <b>uploads</b> " }
    expect(merged.reload).to have_attributes(problem?: true, problem: "Broke <b>uploads</b>", problem_person: "dana@example.com")
    follow_redirect!
    expect(response.body).to include("Broke &lt;b&gt;uploads&lt;/b&gt; (dana@example.com)", "1 of 1")

    delete proposal_problem_path(merged)
    expect(merged.reload).to have_attributes(problem?: false, problem_found_by: "dismissed")
  end

  it "takes a problem only with words, and only for what was merged" do
    merged, open = proposal(1), proposal(2, state: "open", merged_at: nil)
    post proposal_problem_path(merged), params: { problem: " " }
    expect(merged.reload.problem?).to be(false)
    post proposal_problem_path(open), params: { problem: "x" }
    expect(response).to have_http_status(:not_found)
  end

  it "takes a problem only from a signed-in person", :signed_out do
    merged = proposal(1)
    post proposal_problem_path(merged), params: { problem: "Broke uploads" }

    expect(response).to redirect_to(new_session_path)
    expect(merged.reload.problem?).to be(false)
  end

  it "says when nothing has been read, and is linked from every page" do
    get track_record_path
    expect(response.body).to include("Nothing read yet")
    get root_path
    expect(response.body).to include(track_record_path)
  end
end

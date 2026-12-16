# A person saying that a merged pull request caused a problem, or that it didn't. Either is only a
# note in the record, with their name on it: nothing is changed on GitHub.
class ProblemsController < ApplicationController
  def create
    proposal = Proposal.merged.find(params[:proposal_id])
    what = params[:problem].to_s.strip.first(500)
    return redirect_to track_record_path, alert: "Say what went wrong with ##{proposal.number}." if what.empty?

    proposal.found_problem("person", what, by: Current.user.email_address)
    redirect_to track_record_path, notice: "##{proposal.number} is recorded as having caused a problem."
  end

  def destroy
    proposal = Proposal.merged.find(params[:proposal_id])
    proposal.dismiss_problem(by: Current.user.email_address)
    redirect_to track_record_path, notice: "##{proposal.number} is recorded as having caused no problem."
  end
end

# How the harness's pull requests have turned out.
class TrackRecordsController < ApplicationController
  def show
    render Views::TrackRecords::Show.new(proposals: Proposal.order(opened_at: :desc, id: :desc).to_a, notice:, alert:)
  end
end

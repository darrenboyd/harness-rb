# The record's page: what is kept, and how the harness's pull requests have turned out.
class TrackRecordsController < ApplicationController
  open_to_visitors :show

  def show
    kept = { jobs: JobRecord.count, runs: Run.count, events: RunEvent.count, pulls: Proposal.count }
    render Views::TrackRecords::Show.new(proposals: Proposal.order(opened_at: :desc, id: :desc).to_a, kept:, notice:, alert:)
  end
end

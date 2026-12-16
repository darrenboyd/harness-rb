# Asks GitHub how CI went for what the harness pushed (app/models/ci_results.rb). With nothing to
# ask about, it asks nothing.
class CiResultsJob < ApplicationJob
  def perform(*) = CiResults.new.call.each { Rails.logger.info("[ci] #{it}") }
end

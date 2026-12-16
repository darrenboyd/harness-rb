# Reads what became of the harness's pull requests (app/models/track_record.rb).
class TrackRecordJob < ApplicationJob
  def perform(*) = TrackRecord.new.call.each { Rails.logger.info("[track] #{it}") }
end

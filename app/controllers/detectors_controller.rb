# The detector's page: what it found the last time it looked at each project.
class DetectorsController < ApplicationController
  open_to_visitors :show

  def show
    render Views::Detectors::Show.new(findings: Findings.all)
  end
end

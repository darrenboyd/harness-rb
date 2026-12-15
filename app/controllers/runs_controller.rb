class RunsController < ApplicationController
  def show
    render Views::Runs::Show.new(run: Run.includes(:work_items, :events).find(params[:id]))
  end
end

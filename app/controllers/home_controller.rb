# The home page: what needs a person, and the five parts with what each has lately done.
class HomeController < ApplicationController
  open_to_visitors :show

  def show
    render Views::Home::Show.new(overview: Overview.new, stopped: (KillSwitch.reason unless Current.sample), job: (GemUpgradesJob.current unless Current.sample),
                                 jobs: JobRecord.recent.limit(5).to_a, notice:, alert:)
  end
end

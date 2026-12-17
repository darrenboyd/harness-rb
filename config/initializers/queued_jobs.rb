# The only jobs this app works. The web role can write to the queue, and the job role, which holds
# the credentials, works what it finds there. Left alone it would run any job class a row names,
# and Solid Queue brings one that evaluates a string of Ruby. Anything else fails before it runs.
module QueuedJobs
  ALLOWED = %w[GemUpgradesJob ClearFinishedJobsJob CiResultsJob TrackRecordJob PullChangesJob].freeze

  Refused = Class.new(StandardError)

  def execute(job_data)
    name = job_data["job_class"]
    raise Refused, "#{name.inspect} is not a job this app works (config/initializers/queued_jobs.rb)" unless ALLOWED.include?(name)
    super
  end
end

ActiveSupport.on_load(:active_job) { singleton_class.prepend(QueuedJobs) }

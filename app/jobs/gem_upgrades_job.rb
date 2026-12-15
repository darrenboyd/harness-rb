# The gem-upgrade job for every project, one after another. This is what the schedule runs
# (config/recurring.yml), and what `bin/rails harness:gems` runs by hand.
#
# It is safe to run at any time and any number of times: each project's work is claimed with a
# lease, so a second copy finds the project taken and does nothing, and a copy that is killed
# (a deploy stops the container it runs in) leaves a run that the next one clears away.
class GemUpgradesJob < ApplicationJob
  queue_as :default

  # The copy of this job that is waiting or being worked, if there is one: [ :queued or :running, since when ].
  # Read from Solid Queue's own tables, so it is only known where Solid Queue is the queue.
  def self.current
    return unless queue_adapter_name == "solid_queue"

    job = SolidQueue::Job.where(class_name: name, finished_at: nil).where.missing(:failed_execution).order(:created_at).first or return
    job.claimed_execution ? [ :running, job.claimed_execution.created_at ] : [ :queued, job.created_at ]
  end

  def perform(project: nil, dry: false, push: Rails.application.config_for(:harness).fetch(:scheduled_job_pushes), max: 2, repairs: 1, by: nil, out: LogLines.new)
    record = JobRecord.start(started_by:, person: by, dry:) # by: who pressed the button; a label, and nothing acts on it
    projects = project ? [ Project.find_by!(name: project) ] : Project.order(:name).to_a
    if projects.empty?
      problem = "no projects: nothing to do (bin/rails db:seed creates them)"
      out.puts problem
    end
    projects.each do |settings|
      out.puts "", "#### #{settings.name}"
      turn = record.turn(settings.name, out:)
      job = GemJob.new(project: settings, dry:, push:, max:, repairs:, out: turn)
      turn.decided(job.call, worked: dry ? nil : job.worked)
    rescue StandardError => e # one project's trouble doesn't stop the next project's work
      message = "#{e.class}: #{e.message.lines.first(5).join}"
      out.puts "#{settings.name} failed: #{message}"
      turn&.failed(message)
    ensure
      turn&.finish
    end
  rescue StandardError => e
    problem = "#{e.class}: #{e.message.lines.first(5).join}"
    raise
  ensure
    record&.finish(problem:)
  end

  private

  # What started this copy of the job. The queue's own tables tell the schedule from the Work page. Run without a queue, it was a command.
  def started_by
    return "command" unless self.class.queue_adapter_name == "solid_queue"

    queued = SolidQueue::Job.find_by(active_job_id: job_id) or return "command"
    queued.recurring_execution ? "schedule" : "page"
  end

  # Something to `puts` to when nobody is watching: each line goes to the log.
  class LogLines
    def puts(*lines) = lines.flatten.join("\n").each_line { Rails.logger.info("[gems] #{it.chomp}") unless it.strip.empty? }
  end
end

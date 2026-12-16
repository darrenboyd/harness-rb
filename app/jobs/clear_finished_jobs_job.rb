# Clears jobs that finished a while ago out of the queue's tables. A class and not a `command:` in
# config/recurring.yml, because a command is queued as Ruby text, and this app runs none of that.
class ClearFinishedJobsJob < ApplicationJob
  def perform(*) = SolidQueue::Job.clear_finished_in_batches(sleep_between_batches: 0.3)
end

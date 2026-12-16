require "rails_helper"

# The web role can write to the queue, so what is in it is not to be trusted.
RSpec.describe ApplicationJob do
  # What a Solid Queue worker does with a row.
  def work(job_class, *arguments)
    ActiveJob::Base.execute("job_class" => job_class, "job_id" => SecureRandom.uuid, "arguments" => ActiveJob::Arguments.serialize(arguments))
  end

  it "doesn't run code that was put in the queue" do
    $ran = false

    expect { work("SolidQueue::RecurringJob", "$ran = true") }.to raise_error(QueuedJobs::Refused, /SolidQueue::RecurringJob/)
    expect($ran).to be(false)
  end

  it "doesn't run any other class a row names, or a row that names none" do
    [ "ApplicationJob", "::GemUpgradesJob", "Kernel", nil ].each { |name| expect { work(name) }.to raise_error(QueuedJobs::Refused) }
  end

  it "works its own jobs" do
    allow_any_instance_of(GemUpgradesJob).to receive(:work)
    queue = stub_const("SolidQueue::Job", double(clear_finished_in_batches: nil)) # the test database has no queue tables

    QueuedJobs::ALLOWED.each { |name| work(name) }

    expect(queue).to have_received(:clear_finished_in_batches)
  end

  it "has every scheduled job on its list, as a class and not as text" do
    tasks = YAML.load_file(Rails.root.join("config/recurring.yml")).fetch("production").values

    expect(tasks.map { it["class"] }).to match_array(QueuedJobs::ALLOWED)
    expect(tasks.filter_map { it["command"] }).to be_empty
  end
end

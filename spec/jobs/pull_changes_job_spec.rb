require "rails_helper"

RSpec.describe PullChangesJob do
  let(:changes) { instance_double(PullChanges, call: { "blog" => "#4 was merged", "shop" => "#1 was closed" }) }

  before do
    allow(PullChanges).to receive(:new).and_return(changes)
    allow(GemUpgradesJob).to receive(:perform_later)
  end

  after { KillSwitch.release }

  it "starts the gem job for one project, and says why" do
    described_class.new.perform

    expect(GemUpgradesJob).to have_received(:perform_later).once.with(project: "blog", because: "#4 was merged")
  end

  it "starts nothing without news, or while the harness is stopped" do
    KillSwitch.engage("a test")
    described_class.new.perform
    KillSwitch.release
    allow(changes).to receive(:call).and_return({})
    described_class.new.perform

    expect(GemUpgradesJob).not_to have_received(:perform_later)
  end

  it "leaves everything alone while a gem job is waiting or running" do
    allow(GemUpgradesJob).to receive(:current).and_return([ :running, 1.minute.ago ])
    described_class.new.perform

    expect(changes).not_to have_received(:call)
  end
end

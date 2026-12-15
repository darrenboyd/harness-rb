# What produced a run, so that two runs can be compared and a surprising one traced back.
class AddVersionsToRuns < ActiveRecord::Migration[8.1]
  def change
    add_column :runs, :model, :string           # the model the agent reported; nil for a run with no model
    add_column :runs, :agent_version, :string   # the version of Claude Code that ran it
    add_column :runs, :prompt_version, :string  # the harness's instructions to an agent, as a digest
    add_column :runs, :policy_version, :string  # the rules that decide and judge, as a digest
    add_column :runs, :harness_commit, :string  # the commit of this repo that was running
  end
end

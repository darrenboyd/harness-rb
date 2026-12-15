class CreateJobRecords < ActiveRecord::Migration[8.1]
  def change
    # One row per job: a pass over the projects, whatever started it and however it ended.
    create_table :job_records do |t|
      t.string :started_by, null: false     # schedule, page or command
      t.boolean :dry, null: false, default: false
      t.string :harness_commit
      t.text :problem                        # something wrong with the job as a whole
      t.jsonb :projects, null: false, default: [] # each project's turn, in order: what was said, decided and went wrong
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps
      t.index :started_at
    end
  end
end

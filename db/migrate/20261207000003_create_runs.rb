class CreateRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :runs do |t|
      t.string :kind, null: false                       # attempt, repair or refresh
      t.string :state, null: false, default: "running"  # running or finished
      t.string :outcome                                 # set when finished: proposed, broke, not_moved, ...
      t.string :record                                  # the directory under runs/ holding everything it left behind
      t.string :base_commit                             # the commit of main it started from
      t.integer :tier
      t.decimal :cost_usd, precision: 10, scale: 4, null: false, default: 0
      t.text :detail                                    # what the scripts printed
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.timestamps
    end

    # One run can answer several pieces of work: gems with advisories are upgraded together.
    create_join_table :runs, :work_items do |t|
      t.index [ :work_item_id, :run_id ], unique: true
      t.index :run_id
    end
  end
end

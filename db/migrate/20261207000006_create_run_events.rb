class CreateRunEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :run_events do |t|
      t.references :run, null: false, foreign_key: true, index: false
      t.integer :seq, null: false       # the event's place in its run, from 1
      t.string :source, null: false     # harness (what trusted code did) or agent (what the worker did and said)
      t.string :kind, null: false       # started, step, finished; said, tool_use, tool_result, denied, result, ...
      t.text :summary, null: false      # one line a person can read
      t.jsonb :data, null: false, default: {}
      t.datetime :at, null: false
      t.index [ :run_id, :seq ], unique: true
    end
  end
end

class AddCiToRuns < ActiveRecord::Migration[8.1]
  def change
    change_table :runs do |t|
      t.string :pushed_commit # what the harness pushed, if it did
      t.string :ci_state      # what the project's CI said about that commit; nil until it is asked
      t.jsonb :ci_checks, null: false, default: []
      t.datetime :ci_read_at
    end
  end
end

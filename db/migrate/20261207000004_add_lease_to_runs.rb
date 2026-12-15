class AddLeaseToRuns < ActiveRecord::Migration[8.1]
  def change
    change_table :runs, bulk: true do |t|
      t.string :project, null: false, default: "shop" # what the lease is on: one live run per project
      t.datetime :lease_expires_at                     # the run's claim on its project holds until then
      t.string :was, null: false, default: "queued"    # the state its work returns to if nothing comes of the run
    end
    change_column_default :runs, :project, from: "shop", to: nil
    add_index :runs, [ :project, :state ]
  end
end

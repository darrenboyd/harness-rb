class AddRetriesToWorkItems < ActiveRecord::Migration[8.1]
  def change
    # Each time a person asked for parked work to be tried again: [{ "at" => time }], oldest first.
    add_column :work_items, :retries, :jsonb, default: [], null: false
  end
end

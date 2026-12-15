class CreateWorkItems < ActiveRecord::Migration[8.1]
  def change
    create_table :work_items do |t|
      t.string :key, null: false, index: { unique: true } # a machine identifier: "shop:gem:puma:8.1.3"
      t.string :project, null: false
      t.string :job_type, null: false
      t.string :state, null: false, default: "queued", index: true
      t.integer :tier
      t.string :title, null: false
      t.text :reason
      t.jsonb :facts, null: false, default: {}
      t.datetime :last_seen_at
      t.timestamps
    end
  end
end

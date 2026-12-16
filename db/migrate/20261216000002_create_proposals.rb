class CreateProposals < ActiveRecord::Migration[8.1]
  def change
    create_table :proposals do |t|
      t.string :project, null: false
      t.integer :number, null: false
      t.string :url, null: false
      t.string :title, null: false
      t.string :state, null: false
      t.boolean :overtaken # closed when main already had what it proposed
      t.integer :tier
      t.string :size
      t.boolean :by_model
      t.datetime :opened_at
      t.datetime :merged_at
      t.datetime :closed_at
      t.boolean :edited # by a person, before it was merged; nil when it isn't known
      t.datetime :settled_at # when the two above were read, once it was merged or closed
      t.string :problem_found_by # reverted, moved_back, person; dismissed when a person said it wasn't one
      t.string :problem
      t.string :problem_person
      t.datetime :problem_at
      t.timestamps
      t.index %i[project number], unique: true
    end
  end
end

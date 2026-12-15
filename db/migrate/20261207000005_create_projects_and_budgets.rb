class CreateProjectsAndBudgets < ActiveRecord::Migration[8.1]
  def change
    create_table :projects do |t|
      t.string :name, null: false, index: { unique: true } # what work items and runs call it: "shop"
      t.string :owner, null: false                         # on GitHub
      t.string :repo, null: false
      t.decimal :monthly_budget_usd, precision: 10, scale: 2, null: false, default: 10 # all model spend on this project in a calendar month
      t.decimal :run_budget_usd, precision: 10, scale: 2, null: false, default: 2      # the most one agent run may spend
      t.timestamps
    end

    # The most this run was allowed to spend: 0 for a run that uses no model.
    add_column :runs, :budget_usd, :decimal, precision: 10, scale: 2, null: false, default: 0
  end
end

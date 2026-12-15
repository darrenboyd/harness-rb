class CreateUsersAndSessions < ActiveRecord::Migration[8.1]
  def change
    create_table :users do |t|
      t.string :email_address, null: false, index: { unique: true }
      t.string :password_digest, null: false
      t.timestamps
    end

    # One browser's sign-in. Deleting the row signs that browser out, whatever cookie it still holds.
    create_table :sessions do |t|
      t.references :user, null: false, foreign_key: true
      t.string :ip_address
      t.string :user_agent
      t.timestamps
    end

    add_column :job_records, :started_by_person, :string # who pressed the button, when a page started it
  end
end

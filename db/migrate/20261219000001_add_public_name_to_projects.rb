# What a project is called on pages read by someone who isn't signed in.
class AddPublicNameToProjects < ActiveRecord::Migration[8.1]
  def change
    add_column :projects, :public_name, :string
  end
end

class AddPullRequestToWorkItems < ActiveRecord::Migration[8.1]
  def change
    change_table :work_items, bulk: true do |t|
      t.integer :pull_number   # the pull request that answers this work, if one was ever opened
      t.string :pull_url
      t.integer :pull_behind   # commits main has that an open pull request lacks; nil once it's closed or merged
    end
  end
end

class AddAssistanceClosureAndSessionActivity < ActiveRecord::Migration[8.1]
  def change
    add_column :account_assistance_requests, :closed_at, :datetime
    add_index :account_assistance_requests, :closed_at
    add_column :sessions, :last_activity_at, :datetime
  end
end

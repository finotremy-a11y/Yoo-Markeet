class CreateAccountAssistanceRequests < ActiveRecord::Migration[8.1]
  def change
    create_table :account_assistance_requests do |t|
      t.string :contact_email, null: false
      t.string :status, null: false, default: "received"

      t.timestamps
    end
    add_index :account_assistance_requests, [ :contact_email, :created_at ]
  end
end

class AddAccountSecurityToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :email_verified_at, :datetime
    add_column :users, :unverified_account_expires_at, :datetime
    add_column :users, :email_verification_token_digest, :string
    add_column :users, :email_verification_token_expires_at, :datetime
    add_column :users, :pending_email_address, :string
    add_column :users, :secondary_email_address, :string
    add_column :users, :secondary_email_verified_at, :datetime
    add_column :users, :pending_secondary_email_address, :string
    add_column :users, :secondary_email_token_digest, :string
    add_column :users, :secondary_email_token_expires_at, :datetime
    add_column :users, :email_change_token_digest, :string
    add_column :users, :email_change_token_expires_at, :datetime
    add_column :users, :service_email_notifications, :boolean, null: false, default: true
    add_column :users, :promotional_emails_enabled, :boolean, null: false, default: false
    add_column :users, :promotional_consent_at, :datetime
    add_column :users, :platform_admin, :boolean, null: false, default: false
    add_column :users, :webauthn_user_handle, :string
    add_column :users, :account_closed_at, :datetime

    add_index :users, :email_verification_token_digest, unique: true, where: "email_verification_token_digest IS NOT NULL"
    add_index :users, :email_change_token_digest, unique: true, where: "email_change_token_digest IS NOT NULL"
    add_index :users, :secondary_email_token_digest, unique: true, where: "secondary_email_token_digest IS NOT NULL"
    add_index :users, :pending_email_address, unique: true, where: "pending_email_address IS NOT NULL"
    add_index :users, :unverified_account_expires_at

    reversible do |direction|
      direction.up do
        execute "UPDATE users SET unverified_account_expires_at = created_at + INTERVAL '30 days' WHERE email_verified_at IS NULL"
      end
    end
    add_index :users, :webauthn_user_handle, unique: true, where: "webauthn_user_handle IS NOT NULL"
    add_index :users, :platform_admin, unique: true, where: "platform_admin = TRUE"

    remove_column :sessions, :ip_address, :string
    add_column :sessions, :mfa_verified_at, :datetime

    create_table :account_email_deliveries do |t|
      t.references :user, null: false, foreign_key: true
      t.string :purpose, null: false
      t.datetime :created_at, null: false
    end
    add_index :account_email_deliveries, [ :user_id, :purpose, :created_at ], name: "index_account_email_deliveries_for_rate_limit"

    create_table :webauthn_credentials do |t|
      t.references :user, null: false, foreign_key: true
      t.string :credential_id, null: false
      t.text :public_key, null: false
      t.bigint :sign_count, null: false, default: 0
      t.jsonb :transports, null: false, default: []
      t.string :name, null: false
      t.datetime :last_used_at
      t.timestamps
    end
    add_index :webauthn_credentials, :credential_id, unique: true
    add_index :webauthn_credentials, [ :user_id, :created_at ]

    create_table :mfa_recovery_codes do |t|
      t.references :user, null: false, foreign_key: true
      t.string :code_digest, null: false
      t.datetime :used_at
      t.timestamps
    end
    add_index :mfa_recovery_codes, :code_digest, unique: true
    add_index :mfa_recovery_codes, [ :user_id, :used_at ]

    create_table :platform_admin_access_logs do |t|
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :subject_type, null: false
      t.string :subject_id, null: false
      t.string :reason, null: false
      t.datetime :created_at, null: false
    end
    add_index :platform_admin_access_logs, [ :subject_type, :subject_id, :created_at ], name: "index_platform_admin_access_logs_on_subject"
  end
end

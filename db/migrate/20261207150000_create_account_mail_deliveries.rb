class CreateAccountMailDeliveries < ActiveRecord::Migration[8.1]
  TOKEN_KINDS = %w[email_verification email_change_confirmation secondary_email_confirmation password_reset].freeze
  KIND_ROLES = {
    "email_verification" => %w[primary],
    "email_change_confirmation" => %w[pending_primary],
    "email_change_alert" => %w[primary secondary],
    "email_change_completed" => %w[former_primary secondary],
    "secondary_email_confirmation" => %w[pending_secondary],
    "secondary_email_alert" => %w[former_secondary primary],
    "secondary_email_added" => %w[primary secondary],
    "password_reset" => %w[primary]
  }.freeze

  def change
    add_column :users, :account_mail_password_reset_generation, :bigint, default: 0, null: false
    add_check_constraint :users, "account_mail_password_reset_generation >= 0",
      name: "users_account_mail_password_reset_generation_non_negative"

    create_table :account_mail_deliveries do |t|
      # Restrictive foreign key: rows are retained until a retention period is validated.
      t.references :user, null: false, foreign_key: true, index: false
      t.uuid :request_key, null: false
      t.string :kind, null: false
      t.string :recipient_role, null: false
      t.text :recipient, null: false
      t.text :token
      t.string :token_digest
      t.text :details, null: false
      t.datetime :expires_at
      t.string :status, null: false, default: "pending"
      t.integer :attempts, null: false, default: 0
      t.datetime :attempted_at
      t.datetime :next_attempt_at
      t.string :last_error_code, limit: 100
      t.timestamps

      t.index [ :request_key, :kind, :recipient_role ], unique: true, name: "index_account_mail_deliveries_on_request"
      t.index [ :user_id, :kind, :created_at ]
      t.index :token_digest, unique: true, where: "token_digest IS NOT NULL"
      t.index :next_attempt_at, where: "status = 'pending'", name: "index_account_mail_deliveries_pending"
      t.index :attempted_at, where: "status = 'sending'", name: "index_account_mail_deliveries_sending"

      t.check_constraint "kind IN (#{KIND_ROLES.keys.map { |kind| "'#{kind}'" }.join(', ')})",
        name: "account_mail_deliveries_kind"
      t.check_constraint KIND_ROLES.map { |kind, roles|
        "(kind = '#{kind}' AND recipient_role IN (#{roles.map { |role| "'#{role}'" }.join(', ')}))"
      }.join(" OR "), name: "account_mail_deliveries_recipient_role"
      token_kinds = TOKEN_KINDS.map { |kind| "'#{kind}'" }.join(", ")
      t.check_constraint "(kind IN (#{token_kinds}) AND token IS NOT NULL AND token_digest IS NOT NULL AND token_digest ~ '^[0-9a-f]{64}$' " \
        "AND expires_at IS NOT NULL) OR (kind NOT IN (#{token_kinds}) AND token IS NULL AND token_digest IS NULL)",
        name: "account_mail_deliveries_token"
      t.check_constraint "status IN ('pending', 'sending', 'sent', 'suppressed', 'failed', 'unknown')",
        name: "account_mail_deliveries_status"
      t.check_constraint "attempts >= 0", name: "account_mail_deliveries_attempts"
      t.check_constraint "(status = 'pending') = (next_attempt_at IS NOT NULL)",
        name: "account_mail_deliveries_schedule"
      t.check_constraint "status = 'pending' OR (attempted_at IS NOT NULL AND attempts > 0)",
        name: "account_mail_deliveries_attempted"
    end
  end
end

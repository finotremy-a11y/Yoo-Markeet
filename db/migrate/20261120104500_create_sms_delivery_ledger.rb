class CreateSmsDeliveryLedger < ActiveRecord::Migration[8.1]
  def change
    create_table :sms_budget_periods do |t|
      t.string :period_key, null: false
      t.string :currency, limit: 3, null: false
      t.integer :unit_exponent, null: false
      t.string :mode, null: false
      t.datetime :starts_at, null: false
      t.datetime :ends_at, null: false
      t.bigint :global_limit_units, null: false
      t.bigint :user_limit_units, null: false
      t.bigint :number_limit_units, null: false
      t.string :approval_reference
      t.timestamps
    end
    add_index :sms_budget_periods, %i[mode currency period_key], unique: true,
      name: "index_sms_budget_periods_on_mode_currency_period"
    add_check_constraint :sms_budget_periods, "mode IN ('test', 'approved')",
      name: "sms_budget_periods_mode_check"
    add_check_constraint :sms_budget_periods, "currency ~ '^[A-Z]{3}$'",
      name: "sms_budget_periods_currency_check"
    add_check_constraint :sms_budget_periods, "unit_exponent BETWEEN 0 AND 3",
      name: "sms_budget_periods_unit_exponent_check"
    add_check_constraint :sms_budget_periods, "starts_at < ends_at",
      name: "sms_budget_periods_range_check"
    add_check_constraint :sms_budget_periods,
      "global_limit_units > 0 AND user_limit_units > 0 AND number_limit_units > 0",
      name: "sms_budget_periods_limits_check"
    add_check_constraint :sms_budget_periods,
      "mode = 'test' OR approval_reference IS NOT NULL AND length(btrim(approval_reference)) > 0",
      name: "sms_budget_periods_approval_check"

    create_table :sms_budget_buckets do |t|
      t.references :sms_budget_period, null: false, foreign_key: true
      t.string :scope_kind, null: false
      t.string :scope_key, null: false
      t.bigint :limit_units, null: false
      t.bigint :reserved_units, null: false, default: 0
      t.bigint :committed_units, null: false, default: 0
      t.timestamps
    end
    add_index :sms_budget_buckets, %i[sms_budget_period_id scope_kind scope_key],
      unique: true, name: "index_sms_budget_buckets_on_period_scope"
    add_check_constraint :sms_budget_buckets, "scope_kind IN ('global', 'user', 'number')",
      name: "sms_budget_buckets_scope_check"
    add_check_constraint :sms_budget_buckets,
      "limit_units > 0 AND reserved_units >= 0 AND committed_units >= 0 AND reserved_units + committed_units <= limit_units",
      name: "sms_budget_buckets_amounts_check"

    create_table :sms_budget_reservations do |t|
      t.references :sms_budget_period, null: false, foreign_key: true
      t.references :user, null: false, foreign_key: true
      t.string :idempotency_key, null: false
      t.string :phone_digest, null: false
      t.bigint :amount_units, null: false
      t.string :status, null: false, default: "reserved"
      t.timestamps
    end
    add_index :sms_budget_reservations, :idempotency_key, unique: true
    add_index :sms_budget_reservations, %i[sms_budget_period_id user_id status],
      name: "index_sms_budget_reservations_on_period_user_status"
    add_check_constraint :sms_budget_reservations, "amount_units > 0",
      name: "sms_budget_reservations_amount_check"
    add_check_constraint :sms_budget_reservations,
      "status IN ('reserved', 'uncertain', 'committed', 'released')",
      name: "sms_budget_reservations_status_check"

    create_table :sms_attempts do |t|
      t.references :user, null: false, foreign_key: true
      t.references :user_phone_contact, null: false, foreign_key: true
      t.references :sms_budget_reservation, null: false, foreign_key: true, index: { unique: true }
      t.references :related_attempt, foreign_key: { to_table: :sms_attempts }
      t.string :operation, null: false
      t.string :status, null: false, default: "reserved"
      t.string :idempotency_key, null: false
      t.integer :contact_revision, null: false
      t.string :phone_digest, null: false
      t.string :request_digest
      t.string :callback_token_digest
      t.string :provider_reference
      t.string :provider_status
      t.datetime :claimed_at
      t.string :claimed_by
      t.datetime :emitted_at
      t.datetime :completed_at
      t.timestamps
    end
    add_index :sms_attempts, :idempotency_key, unique: true
    add_index :sms_attempts, :provider_reference, unique: true,
      where: "provider_reference LIKE 'SM%'",
      name: "index_sms_attempts_unique_message_reference"
    add_index :sms_attempts, :callback_token_digest, unique: true,
      where: "callback_token_digest IS NOT NULL"
    add_index :sms_attempts, %i[user_id created_at]
    add_check_constraint :sms_attempts,
      "operation IN ('verification_start', 'verification_check', 'delivery')",
      name: "sms_attempts_operation_check"
    add_check_constraint :sms_attempts,
      "status IN ('reserved', 'claimed', 'uncertain', 'pending', 'approved', 'accepted', 'queued', 'sending', 'sent', 'delivered', 'undelivered', 'failed', 'canceled', 'rejected', 'cancelled', 'reconciled', 'contradiction')",
      name: "sms_attempts_status_check"
    add_check_constraint :sms_attempts, "contact_revision > 0",
      name: "sms_attempts_contact_revision_check"
    add_check_constraint :sms_attempts,
      "(operation = 'delivery' AND callback_token_digest IS NOT NULL) OR (operation <> 'delivery' AND callback_token_digest IS NULL)",
      name: "sms_attempts_callback_token_check"

    create_table :sms_callback_inboxes do |t|
      t.references :sms_attempt, foreign_key: true
      t.string :event_digest, null: false
      t.string :correlation_digest
      t.string :provider_reference
      t.string :provider_status, null: false
      t.string :error_code
      t.string :disposition, null: false, default: "received"
      t.datetime :received_at, null: false
      t.timestamps
    end
    add_index :sms_callback_inboxes, :event_digest, unique: true
    add_index :sms_callback_inboxes, %i[sms_attempt_id received_at]
    add_check_constraint :sms_callback_inboxes,
      "disposition IN ('received', 'applied', 'stale', 'unmatched', 'contradiction')",
      name: "sms_callback_inboxes_disposition_check"
    add_check_constraint :sms_callback_inboxes,
      "provider_status IN ('accepted', 'queued', 'sending', 'sent', 'delivered', 'undelivered', 'failed', 'canceled')",
      name: "sms_callback_inboxes_provider_status_check"
    add_check_constraint :sms_callback_inboxes,
      "error_code IS NULL OR error_code ~ '^[0-9]{1,10}$'",
      name: "sms_callback_inboxes_error_code_check"

    create_table :sms_delivery_reconciliation_events do |t|
      t.references :sms_attempt, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :action, null: false
      t.string :previous_status, null: false
      t.string :resulting_status, null: false
      t.string :attestation, null: false
      t.string :reason, null: false, limit: 500
      t.string :evidence_reference, null: false
      t.timestamps
    end
    add_index :sms_delivery_reconciliation_events, %i[sms_attempt_id created_at id],
      name: "index_sms_delivery_reconciliation_events_history"
    add_check_constraint :sms_delivery_reconciliation_events,
      "action IN ('confirm_delivered', 'confirm_not_charged')",
      name: "sms_delivery_reconciliation_events_action_check"
    add_check_constraint :sms_delivery_reconciliation_events,
      "length(btrim(attestation)) > 0 AND length(btrim(reason)) > 0 AND length(btrim(evidence_reference)) > 0",
      name: "sms_delivery_reconciliation_events_text_check"
  end
end

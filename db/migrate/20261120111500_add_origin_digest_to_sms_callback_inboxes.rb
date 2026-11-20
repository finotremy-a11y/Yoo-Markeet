class AddOriginDigestToSmsCallbackInboxes < ActiveRecord::Migration[8.1]
  def change
    remove_index :sms_attempts, :sms_budget_reservation_id
    add_index :sms_attempts, :sms_budget_reservation_id
    add_index :sms_attempts, :sms_budget_reservation_id, unique: true,
      where: "operation <> 'verification_check'", name: "index_sms_attempts_unique_budget_owner"
    add_column :sms_callback_inboxes, :origin_digest, :string, null: false
    add_index :sms_callback_inboxes, :origin_digest
    add_check_constraint :sms_callback_inboxes, "origin_digest ~ '^[0-9a-f]{64}$'",
      name: "sms_callback_inboxes_origin_digest_check"
  end
end

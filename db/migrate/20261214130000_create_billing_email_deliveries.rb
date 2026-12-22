class CreateBillingEmailDeliveries < ActiveRecord::Migration[8.1]
  def change
    add_index :billing_document_files, [ :id, :shop_id, :billing_document_id ],
      unique: true, name: "index_billing_document_files_identity"

    create_table :billing_email_deliveries do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :billing_document_file_id, null: false
      t.bigint :professional_customer_id, null: false
      t.bigint :professional_contact_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.uuid :request_key, null: false
      t.string :recipient_digest, limit: 64, null: false
      t.jsonb :eligibility, null: false
      t.string :status, null: false, default: "pending"
      t.datetime :attempted_at
      t.string :last_error_code, limit: 100
      t.timestamps
    end

    add_index :billing_email_deliveries, [ :shop_id, :request_key ], unique: true,
      name: "index_billing_email_deliveries_request"
    add_index :billing_email_deliveries, [ :shop_id, :status ]
    add_index :billing_email_deliveries, [ :billing_document_id, :shop_id ],
      name: "index_billing_email_deliveries_document_fk"
    add_index :billing_email_deliveries, [ :billing_document_file_id, :shop_id, :billing_document_id ],
      name: "index_billing_email_deliveries_file_fk"
    add_index :billing_email_deliveries, [ :professional_customer_id, :shop_id ],
      name: "index_billing_email_deliveries_customer_fk"
    add_index :billing_email_deliveries, [ :professional_contact_id, :shop_id, :professional_customer_id ],
      name: "index_billing_email_deliveries_contact_fk"

    add_foreign_key :billing_email_deliveries, :billing_documents,
      column: [ :billing_document_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_email_delivery_document"
    add_foreign_key :billing_email_deliveries, :billing_document_files,
      column: [ :billing_document_file_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_email_delivery_file"
    add_foreign_key :billing_email_deliveries, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_email_delivery_customer"
    add_foreign_key :billing_email_deliveries, :professional_contacts,
      column: [ :professional_contact_id, :shop_id, :professional_customer_id ],
      primary_key: [ :id, :shop_id, :professional_customer_id ], name: "fk_billing_email_delivery_contact"

    add_check_constraint :billing_email_deliveries,
      "status IN ('pending', 'simulating', 'simulated_accepted', 'simulated_unknown', 'simulated_failed', 'blocked')",
      name: "billing_email_deliveries_status"
    add_check_constraint :billing_email_deliveries, "jsonb_typeof(eligibility) = 'object'",
      name: "billing_email_deliveries_eligibility"
    add_check_constraint :billing_email_deliveries, "recipient_digest ~ '^[0-9a-f]{64}$'",
      name: "billing_email_deliveries_recipient_digest"
  end
end

require Rails.root.join("lib/billing_isolated_schema_guard")

class AttachB2cTestInvoicesToOrders < ActiveRecord::Migration[8.1]
  def up
    BillingIsolatedSchemaGuard.verify!

    add_column :billing_documents, :b2c_order_id, :bigint
    add_column :billing_documents, :b2c_handover_event_id, :bigint
    add_index :billing_documents, [ :b2c_order_id, :shop_id ], name: "index_billing_b2c_order_fk"
    add_index :billing_documents, [ :b2c_handover_event_id, :shop_id, :b2c_order_id ],
      name: "index_billing_b2c_handover_fk"
    add_index :billing_documents, [ :shop_id, :b2c_order_id ], unique: true,
      where: "kind = 'invoice' AND b2c_order_id IS NOT NULL", name: "index_billing_b2c_one_invoice"
    add_foreign_key :billing_documents, :orders, column: [ :b2c_order_id, :shop_id ],
      primary_key: [ :id, :shop_id ], name: "fk_billing_b2c_order"
    add_foreign_key :billing_documents, :billing_b2c_handover_events,
      column: [ :b2c_handover_event_id, :shop_id, :b2c_order_id ],
      primary_key: [ :id, :shop_id, :order_id ], name: "fk_billing_b2c_handover"
    remove_check_constraint :billing_documents, name: "billing_documents_content"
    add_check_constraint :billing_documents, <<~SQL.squish, name: "billing_documents_content"
      number > 0 AND amount_cents > 0 AND jsonb_typeof(snapshot) = 'object'
      AND jsonb_typeof(fiscal_snapshot) = 'object' AND jsonb_typeof(issuer_snapshot) = 'object'
      AND ((kind = 'invoice' AND original_invoice_id IS NULL AND original_kind IS NULL
          AND ((invoice_draft_id IS NOT NULL AND invoice_draft_version_id IS NOT NULL
                AND b2c_order_id IS NULL AND b2c_handover_event_id IS NULL)
            OR (invoice_draft_id IS NULL AND invoice_draft_version_id IS NULL
                AND b2c_order_id IS NOT NULL AND b2c_handover_event_id IS NOT NULL)))
        OR (kind = 'credit' AND invoice_draft_id IS NULL AND invoice_draft_version_id IS NULL
          AND b2c_order_id IS NULL AND b2c_handover_event_id IS NULL
          AND original_invoice_id IS NOT NULL AND original_kind IS NOT NULL AND original_kind = 'invoice'))
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end

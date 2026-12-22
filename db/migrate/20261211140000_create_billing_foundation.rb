class CreateBillingFoundation < ActiveRecord::Migration[8.1]
  def up
    create_table :billing_issuers do |t|
      t.references :shop, null: false, foreign_key: true
      t.string :legal_reference, null: false
      t.jsonb :legal_identity, null: false
      t.bigint :next_number, null: false, default: 1
      t.timestamps
    end
    add_index :billing_issuers, :legal_reference, unique: true
    add_check_constraint :billing_issuers,
      "length(trim(legal_reference)) > 0 AND jsonb_typeof(legal_identity) = 'object' AND legal_identity <> '{}'::jsonb AND next_number > 0",
      name: "billing_issuers_content"

    create_table :billing_issuer_shops do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :billing_issuer, null: false, foreign_key: true
      t.timestamps
    end
    add_index :billing_issuer_shops, :shop_id, unique: true, name: "index_billing_issuer_shop_unique"
    add_index :billing_issuer_shops, [ :shop_id, :billing_issuer_id ], unique: true, name: "index_billing_issuer_shop_identity"

    create_table :billing_documents do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :billing_issuer, null: false, foreign_key: true
      t.bigint :invoice_draft_id
      t.bigint :invoice_draft_version_id
      t.bigint :original_invoice_id
      t.string :original_kind
      t.string :kind, null: false
      t.bigint :number, null: false
      t.uuid :request_key, null: false
      t.bigint :amount_cents, null: false
      t.jsonb :snapshot, null: false
      t.jsonb :fiscal_snapshot, null: false
      t.jsonb :issuer_snapshot, null: false
      t.timestamps
    end
    add_index :billing_documents, [ :id, :shop_id ], unique: true
    add_index :billing_documents, [ :id, :shop_id, :kind ], unique: true, name: "index_billing_documents_kind_identity"
    add_index :billing_documents, [ :id, :shop_id, :original_invoice_id, :kind ], unique: true, name: "index_billing_credit_identity"
    add_index :billing_documents, [ :billing_issuer_id, :number ], unique: true
    add_index :billing_documents, [ :shop_id, :request_key ], unique: true
    add_index :billing_documents, [ :shop_id, :invoice_draft_id ], unique: true, where: "kind = 'invoice'",
      name: "index_billing_one_invoice_per_draft"
    add_index :billing_documents, [ :invoice_draft_id, :shop_id ], name: "index_billing_documents_draft_fk"
    add_index :billing_documents, [ :invoice_draft_version_id, :shop_id, :invoice_draft_id ], name: "index_billing_documents_version_fk"
    add_index :billing_documents, [ :original_invoice_id, :shop_id, :original_kind ], name: "index_billing_documents_original_fk"
    add_foreign_key :billing_documents, :billing_issuer_shops, column: [ :shop_id, :billing_issuer_id ],
      primary_key: [ :shop_id, :billing_issuer_id ], name: "fk_billing_document_issuer_shop"
    add_foreign_key :billing_documents, :invoice_drafts, column: [ :invoice_draft_id, :shop_id ],
      primary_key: [ :id, :shop_id ], name: "fk_billing_document_draft"
    add_foreign_key :billing_documents, :invoice_draft_versions, column: [ :invoice_draft_version_id, :shop_id, :invoice_draft_id ],
      primary_key: [ :id, :shop_id, :invoice_draft_id ], name: "fk_billing_document_version"
    add_foreign_key :billing_documents, :billing_documents, column: [ :original_invoice_id, :shop_id, :original_kind ],
      primary_key: [ :id, :shop_id, :kind ], name: "fk_billing_document_original"
    add_check_constraint :billing_documents, <<~SQL.squish, name: "billing_documents_content"
      number > 0 AND amount_cents > 0 AND jsonb_typeof(snapshot) = 'object'
      AND jsonb_typeof(fiscal_snapshot) = 'object' AND jsonb_typeof(issuer_snapshot) = 'object'
      AND ((kind = 'invoice' AND invoice_draft_id IS NOT NULL AND invoice_draft_version_id IS NOT NULL
            AND original_invoice_id IS NULL AND original_kind IS NULL)
        OR (kind = 'credit' AND invoice_draft_id IS NULL AND invoice_draft_version_id IS NULL
            AND original_invoice_id IS NOT NULL AND original_kind IS NOT NULL AND original_kind = 'invoice'))
    SQL

    create_table :billing_document_deliveries do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :delivery_note_id, null: false
      t.string :document_kind, null: false, default: "invoice"
      t.timestamps
    end
    add_index :billing_document_deliveries, [ :shop_id, :delivery_note_id ], unique: true, name: "index_billing_one_invoice_per_note"
    add_index :billing_document_deliveries, [ :billing_document_id, :shop_id, :delivery_note_id ], unique: true,
      name: "index_billing_delivery_identity"
    add_index :billing_document_deliveries, [ :billing_document_id, :shop_id, :document_kind ], name: "index_billing_delivery_document_fk"
    add_foreign_key :billing_document_deliveries, :delivery_notes, column: [ :delivery_note_id, :shop_id ],
      primary_key: [ :id, :shop_id ], name: "fk_billing_delivery_note"
    add_foreign_key :billing_document_deliveries, :billing_documents, column: [ :billing_document_id, :shop_id, :document_kind ],
      primary_key: [ :id, :shop_id, :kind ], name: "fk_billing_delivery_document"
    add_check_constraint :billing_document_deliveries, "document_kind = 'invoice'", name: "billing_delivery_invoice_only"

    create_table :billing_invoice_lines do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :delivery_note_id, null: false
      t.bigint :source_item_id, null: false
      t.decimal :quantity, null: false
      t.bigint :base_cents, null: false
      t.bigint :commercial_cents, null: false
      t.jsonb :data, null: false
      t.timestamps
    end
    add_index :billing_invoice_lines, [ :id, :shop_id, :billing_document_id ], unique: true, name: "index_billing_invoice_line_identity"
    add_index :billing_invoice_lines, [ :billing_document_id, :delivery_note_id, :source_item_id ], unique: true,
      name: "index_billing_invoice_line_source"
    add_index :billing_invoice_lines, [ :billing_document_id, :shop_id, :delivery_note_id ], name: "index_billing_invoice_line_delivery_fk"
    add_foreign_key :billing_invoice_lines, :billing_document_deliveries,
      column: [ :billing_document_id, :shop_id, :delivery_note_id ],
      primary_key: [ :billing_document_id, :shop_id, :delivery_note_id ], name: "fk_billing_invoice_line_delivery"
    add_check_constraint :billing_invoice_lines,
      "quantity > 0 AND quantity <= 1000000000 AND quantity = trunc(quantity, 3) AND base_cents >= 0 AND commercial_cents >= 0 AND jsonb_typeof(data) = 'object'",
      name: "billing_invoice_line_content"

    create_table :billing_credit_lines do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :original_invoice_id, null: false
      t.bigint :billing_invoice_line_id, null: false
      t.string :document_kind, null: false, default: "credit"
      t.decimal :quantity, null: false
      t.bigint :base_cents, null: false
      t.bigint :commercial_cents, null: false
      t.jsonb :data, null: false
      t.timestamps
    end
    add_index :billing_credit_lines, [ :billing_document_id, :billing_invoice_line_id ], unique: true, name: "index_billing_credit_line_unique"
    add_index :billing_credit_lines, [ :billing_document_id, :shop_id, :original_invoice_id, :document_kind ], name: "index_billing_credit_line_document_fk"
    add_index :billing_credit_lines, [ :billing_invoice_line_id, :shop_id, :original_invoice_id ], name: "index_billing_credit_line_original_fk"
    add_foreign_key :billing_credit_lines, :billing_documents,
      column: [ :billing_document_id, :shop_id, :original_invoice_id, :document_kind ],
      primary_key: [ :id, :shop_id, :original_invoice_id, :kind ], name: "fk_billing_credit_line_document"
    add_foreign_key :billing_credit_lines, :billing_invoice_lines,
      column: [ :billing_invoice_line_id, :shop_id, :original_invoice_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_credit_line_original"
    add_check_constraint :billing_credit_lines,
      "document_kind = 'credit' AND quantity > 0 AND quantity <= 1000000000 AND quantity = trunc(quantity, 3) AND base_cents >= 0 AND commercial_cents >= 0 AND jsonb_typeof(data) = 'object'",
      name: "billing_credit_line_content"

    execute <<~SQL
      CREATE FUNCTION prevent_billing_record_mutation() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        RAISE EXCEPTION 'billing records are immutable' USING ERRCODE = '55000';
      END;
      $$;
    SQL
    execute <<~SQL
      CREATE FUNCTION prevent_billing_issuer_identity_change() RETURNS trigger
      LANGUAGE plpgsql AS $$
      BEGIN
        IF NEW.shop_id IS DISTINCT FROM OLD.shop_id OR NEW.legal_reference IS DISTINCT FROM OLD.legal_reference
          OR NEW.legal_identity IS DISTINCT FROM OLD.legal_identity THEN
          RAISE EXCEPTION 'billing issuer identity is immutable' USING ERRCODE = '55000';
        END IF;
        RETURN NEW;
      END;
      $$;
      CREATE TRIGGER billing_issuer_identity_immutable BEFORE UPDATE ON billing_issuers
      FOR EACH ROW EXECUTE FUNCTION prevent_billing_issuer_identity_change();
    SQL
    %w[billing_documents billing_document_deliveries billing_invoice_lines billing_credit_lines].each do |table|
      execute "CREATE TRIGGER #{table}_immutable BEFORE UPDATE OR DELETE ON #{table} FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
    end
  end

  def down
    drop_table :billing_credit_lines
    drop_table :billing_invoice_lines
    drop_table :billing_document_deliveries
    drop_table :billing_documents
    drop_table :billing_issuer_shops
    drop_table :billing_issuers
    execute "DROP FUNCTION prevent_billing_record_mutation()"
    execute "DROP FUNCTION prevent_billing_issuer_identity_change()"
  end
end

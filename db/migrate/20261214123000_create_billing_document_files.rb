class CreateBillingDocumentFiles < ActiveRecord::Migration[8.1]
  def up
    create_table :billing_document_files do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.string :kind, null: false
      t.string :media_type, null: false
      t.binary :content, null: false
      t.bigint :byte_size, null: false
      t.string :sha256, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_document_files, [ :billing_document_id, :shop_id ], name: "index_billing_file_document_fk"
    add_index :billing_document_files, [ :billing_document_id, :kind ], unique: true, name: "index_billing_file_kind"
    add_foreign_key :billing_document_files, :billing_documents,
      column: [ :billing_document_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :billing_document_files, <<~SQL.squish, name: "billing_document_file_content"
      ((kind = 'specimen_pdf' AND media_type = 'application/pdf')
        OR (kind = 'synthetic_payload' AND media_type = 'application/octet-stream'))
      AND byte_size BETWEEN 1 AND 10485760 AND byte_size = octet_length(content)
      AND sha256 = encode(sha256(content), 'hex')
    SQL
    execute <<~SQL
      CREATE TRIGGER billing_document_files_immutable BEFORE UPDATE OR DELETE ON billing_document_files
      FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()
    SQL
  end

  def down
    drop_table :billing_document_files
  end
end

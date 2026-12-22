class DistinguishSyntheticAndDefinitiveBillingFiles < ActiveRecord::Migration[8.1]
  def up
    replace_content_constraint(<<~SQL.squish)
      ((kind IN ('specimen_pdf', 'original_pdf', 'synthetic_original_pdf', 'definitive_original_pdf')
          AND media_type = 'application/pdf')
        OR (kind = 'synthetic_payload' AND media_type = 'application/octet-stream'))
      AND byte_size BETWEEN 1 AND 10485760 AND byte_size = octet_length(content)
      AND sha256 = encode(sha256(content), 'hex')
    SQL
    add_index :billing_document_files, :billing_document_id, unique: true,
      where: "kind IN ('original_pdf', 'synthetic_original_pdf', 'definitive_original_pdf')",
      name: "index_billing_document_single_original_file"
  end

  def down
    if select_value(<<~SQL).to_s == "t"
      SELECT EXISTS (
        SELECT 1 FROM billing_document_files
        WHERE kind IN ('synthetic_original_pdf', 'definitive_original_pdf')
      )
    SQL
      raise ActiveRecord::IrreversibleMigration, "Synthetic and definitive original file kinds are in use"
    end

    remove_index :billing_document_files, name: "index_billing_document_single_original_file"
    replace_content_constraint(<<~SQL.squish)
      ((kind IN ('specimen_pdf', 'original_pdf') AND media_type = 'application/pdf')
        OR (kind = 'synthetic_payload' AND media_type = 'application/octet-stream'))
      AND byte_size BETWEEN 1 AND 10485760 AND byte_size = octet_length(content)
      AND sha256 = encode(sha256(content), 'hex')
    SQL
  end

  private
    def replace_content_constraint(expression)
      remove_check_constraint :billing_document_files, name: "billing_document_file_content"
      add_check_constraint :billing_document_files, expression, name: "billing_document_file_content"
    end
end

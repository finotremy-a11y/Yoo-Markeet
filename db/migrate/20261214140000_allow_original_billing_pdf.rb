class AllowOriginalBillingPdf < ActiveRecord::Migration[8.1]
  def up
    replace_content_constraint(<<~SQL.squish)
      ((kind IN ('specimen_pdf', 'original_pdf') AND media_type = 'application/pdf')
        OR (kind = 'synthetic_payload' AND media_type = 'application/octet-stream'))
      AND byte_size BETWEEN 1 AND 10485760 AND byte_size = octet_length(content)
      AND sha256 = encode(sha256(content), 'hex')
    SQL
  end

  def down
    replace_content_constraint(<<~SQL.squish)
      ((kind = 'specimen_pdf' AND media_type = 'application/pdf')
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

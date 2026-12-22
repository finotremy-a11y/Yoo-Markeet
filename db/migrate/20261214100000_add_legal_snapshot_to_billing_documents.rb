class AddLegalSnapshotToBillingDocuments < ActiveRecord::Migration[8.1]
  def change
    add_column :billing_documents, :legal_snapshot, :jsonb
    add_check_constraint :billing_documents, "legal_snapshot IS NOT NULL AND jsonb_typeof(legal_snapshot) = 'object'",
      name: "billing_document_legal_snapshot", validate: false
  end
end

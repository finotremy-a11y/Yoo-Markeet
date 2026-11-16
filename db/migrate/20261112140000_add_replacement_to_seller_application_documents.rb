class AddReplacementToSellerApplicationDocuments < ActiveRecord::Migration[8.1]
  def change
    add_reference :seller_application_documents, :replaces_document,
      foreign_key: { to_table: :seller_application_documents },
      index: { unique: true, where: "replaces_document_id IS NOT NULL", name: "index_seller_documents_on_replacement" }
  end
end

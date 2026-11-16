class AddInvoiceSelectionMode < ActiveRecord::Migration[8.1]
  def change
    add_column :invoice_drafts, :selection_mode, :string, null: false, default: "selected"
    add_check_constraint :invoice_drafts, "selection_mode IN ('selected', 'month')", name: "invoice_drafts_selection_mode_check"
  end
end

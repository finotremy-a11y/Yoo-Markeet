class CreateSellerIndicatorExportEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :seller_indicator_export_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.string :kind, null: false
      t.datetime :created_at, null: false
    end
    add_index :seller_indicator_export_events, [ :shop_id, :created_at, :id ],
      name: "index_seller_indicator_export_events_for_history"
    add_check_constraint :seller_indicator_export_events, "kind = 'indicators_csv_pdf'",
      name: "seller_indicator_export_events_kind_check"
  end
end

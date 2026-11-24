class AddShopContextToSessions < ActiveRecord::Migration[8.1]
  def change
    add_reference :sessions, :selected_shop, foreign_key: { to_table: :shops, on_delete: :nullify }
    add_column :sessions, :shop_context_version, :bigint, null: false, default: 0
    add_check_constraint :sessions, "shop_context_version >= 0", name: "sessions_shop_context_version_check"
  end
end

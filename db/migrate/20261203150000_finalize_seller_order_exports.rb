class FinalizeSellerOrderExports < ActiveRecord::Migration[8.1]
  def change
    add_column :seller_order_exports, :ready_at, :datetime
  end
end

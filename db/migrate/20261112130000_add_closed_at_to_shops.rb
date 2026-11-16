class AddClosedAtToShops < ActiveRecord::Migration[8.1]
  def change
    add_column :shops, :closed_at, :datetime
    add_index :shops, :closed_at
  end
end

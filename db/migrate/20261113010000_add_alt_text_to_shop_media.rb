class AddAltTextToShopMedia < ActiveRecord::Migration[8.1]
  def change
    add_column :shop_media, :alt_text, :string, limit: 200, null: false
  end
end

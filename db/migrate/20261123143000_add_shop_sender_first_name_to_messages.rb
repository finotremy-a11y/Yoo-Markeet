class AddShopSenderFirstNameToMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :messages, :shop_sender_first_name, :string, limit: 80
  end
end

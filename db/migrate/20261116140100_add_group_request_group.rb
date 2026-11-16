class AddGroupRequestGroup < ActiveRecord::Migration[8.1]
  def change
    add_column :group_requests, :group_id, :bigint
    add_index :group_requests, [ :group_id, :shop_id ]
    add_foreign_key :group_requests, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
  end
end

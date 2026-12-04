class CreateProductCategoryEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :product_category_events do |t|
      t.references :product_category, null: false, foreign_key: { on_delete: :restrict }
      t.references :actor, null: false, foreign_key: { to_table: :users, on_delete: :restrict }
      t.string :action, null: false
      t.string :reason, limit: 500, null: false
      t.string :previous_name, limit: 200
      t.string :new_name, limit: 200
      t.datetime :created_at, null: false
    end
    add_index :product_category_events, [ :product_category_id, :created_at, :id ], name: "index_category_events_on_category_and_time"
    add_index :product_category_events, [ :created_at, :id ], name: "index_category_events_on_time"
    add_check_constraint :product_category_events, "char_length(btrim(reason)) > 0", name: "category_events_reason_present"
    add_check_constraint :product_category_events, <<~SQL.squish, name: "category_events_action_values"
      (action = 'created' AND previous_name IS NULL AND new_name IS NOT NULL AND char_length(btrim(new_name)) > 0) OR
      (action = 'renamed' AND previous_name IS NOT NULL AND char_length(btrim(previous_name)) > 0 AND new_name IS NOT NULL AND char_length(btrim(new_name)) > 0 AND previous_name <> new_name) OR
      (action = 'archived' AND previous_name IS NOT NULL AND char_length(btrim(previous_name)) > 0 AND new_name IS NULL)
    SQL
  end
end

class CreateProductCodeCorrections < ActiveRecord::Migration[8.1]
  def up
    create_table :product_code_reservations do |t|
      t.references :shop, null: false, foreign_key: { on_delete: :restrict }, index: false
      t.references :product, null: false, index: true
      t.string :code, limit: 100, collation: "C", null: false
      t.datetime :created_at, null: false
    end
    add_index :product_code_reservations, [ :shop_id, :code ], unique: true,
      name: "index_code_reservations_on_shop_and_code"
    add_index :product_code_reservations, [ :shop_id, :product_id, :code ], unique: true,
      name: "index_code_reservations_on_shop_product_code"
    add_check_constraint :product_code_reservations,
      "code ~ '^[A-Za-z0-9]' AND code !~ '[^A-Za-z0-9._/-]'",
      name: "product_code_reservations_format_check"
    add_foreign_key :product_code_reservations, :products,
      column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ], on_delete: :restrict,
      name: "fk_code_reservations_product_shop"

    execute <<~SQL
      INSERT INTO product_code_reservations (shop_id, product_id, code, created_at)
      SELECT shop_id, id, code, CURRENT_TIMESTAMP FROM products WHERE code IS NOT NULL
    SQL
    execute <<~SQL
      ALTER TABLE products ADD CONSTRAINT fk_products_current_code_reservation
      FOREIGN KEY (shop_id, id, code)
      REFERENCES product_code_reservations (shop_id, product_id, code)
      ON DELETE NO ACTION DEFERRABLE INITIALLY DEFERRED
    SQL

    create_table :product_code_corrections do |t|
      t.references :shop, null: false, foreign_key: { on_delete: :restrict }, index: false
      t.references :product, null: false, index: false
      t.references :actor, null: false, foreign_key: { to_table: :users, on_delete: :restrict }, index: false
      t.string :previous_code, limit: 100, collation: "C", null: false
      t.string :new_code, limit: 100, collation: "C", null: false
      t.string :reason, limit: 500, null: false
      t.uuid :request_reference, null: false
      t.datetime :created_at, null: false
    end
    add_index :product_code_corrections, :request_reference, unique: true
    add_index :product_code_corrections, [ :shop_id, :created_at, :id ], name: "index_code_corrections_on_shop_time"
    add_index :product_code_corrections, [ :product_id, :created_at, :id ], name: "index_code_corrections_on_product_time"
    add_index :product_code_corrections, [ :actor_id, :created_at ], name: "index_code_corrections_on_actor_time"
    add_check_constraint :product_code_corrections,
      "reason = btrim(reason, E' \\t\\n\\r\\f\\013') AND char_length(reason) BETWEEN 10 AND 500",
      name: "product_code_corrections_reason_check"
    add_check_constraint :product_code_corrections, "previous_code <> new_code",
      name: "product_code_corrections_distinct_codes"
    add_foreign_key :product_code_corrections, :products,
      column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ], on_delete: :restrict,
      name: "fk_code_corrections_product_shop"
    add_foreign_key :product_code_corrections, :product_code_reservations,
      column: [ :shop_id, :product_id, :previous_code ], primary_key: [ :shop_id, :product_id, :code ],
      on_delete: :restrict, name: "fk_code_corrections_previous_reservation"
    add_foreign_key :product_code_corrections, :product_code_reservations,
      column: [ :shop_id, :product_id, :new_code ], primary_key: [ :shop_id, :product_id, :code ],
      on_delete: :restrict, name: "fk_code_corrections_new_reservation"
  end

  def down
    drop_table :product_code_corrections
    execute "ALTER TABLE products DROP CONSTRAINT fk_products_current_code_reservation"
    drop_table :product_code_reservations
  end
end

class CreateProfessionalCustomers < ActiveRecord::Migration[8.1]
  def change
    create_table :professional_customers do |t|
      t.references :shop, null: false, foreign_key: true
      t.string :name, null: false
      t.string :reference
      t.text :commercial_terms, null: false, default: ""
      t.text :payment_terms, null: false, default: ""
      t.text :instructions, null: false, default: ""
      t.datetime :archived_at
      t.timestamps
    end
    add_index :professional_customers, [ :id, :shop_id ], unique: true
    add_index :professional_customers, [ :shop_id, :archived_at ]

    create_table :professional_contacts do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :professional_customer_id, null: false
      t.string :name, null: false
      t.string :email_address, null: false
      t.string :phone
      t.string :functions, array: true, null: false, default: []
      t.datetime :archived_at
      t.timestamps
    end
    add_check_constraint :professional_contacts,
      "functions <@ ARRAY['ordering', 'delivery', 'accounting', 'billing']::varchar[] AND cardinality(functions) > 0",
      name: "professional_contacts_functions_check"

    create_table :professional_addresses do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :professional_customer_id, null: false
      t.string :purpose, null: false
      t.text :address, null: false
      t.text :instructions, null: false, default: ""
      t.datetime :archived_at
      t.timestamps
    end
    add_check_constraint :professional_addresses, "purpose IN ('delivery', 'billing')",
      name: "professional_addresses_purpose_check"

    create_table :professional_customer_accesses do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :professional_customer_id, null: false
      t.references :user, null: false, foreign_key: true
      t.boolean :can_order, null: false, default: false
      t.boolean :can_view_deliveries, null: false, default: false
      t.boolean :can_view_invoice_drafts, null: false, default: false
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :professional_customer_accesses, [ :professional_customer_id, :user_id ], unique: true,
      name: "index_professional_accesses_customer_user"
    add_index :professional_customer_accesses, [ :user_id, :revoked_at ]

    %i[professional_contacts professional_addresses professional_customer_accesses].each do |table|
      add_index table, :professional_customer_id
      add_foreign_key table, :professional_customers,
        column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ]
    end
    %i[professional_contacts professional_addresses].each do |table|
      add_index table, [ :id, :shop_id, :professional_customer_id ], unique: true,
        name: "index_#{table}_identity"
      add_index table, [ :professional_customer_id, :archived_at ]
    end

    create_table :professional_customer_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :professional_customer_id, null: false
      t.bigint :actor_id
      t.string :record_type, null: false
      t.bigint :record_id, null: false
      t.string :action, null: false
      t.jsonb :changed_fields, null: false
      t.timestamps
    end
    add_index :professional_customer_events, [ :professional_customer_id, :created_at ],
      name: "index_professional_events_customer_time"
    add_index :professional_customer_events, :actor_id
    add_foreign_key :professional_customer_events, :users, column: :actor_id
    add_foreign_key :professional_customer_events, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ]

    %i[carts orders].each do |table|
      add_column table, :professional_customer_id, :bigint
      add_index table, :professional_customer_id
      add_foreign_key table, :professional_customers,
        column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ]
    end
    %i[ordering_contact_id delivery_contact_id billing_contact_id].each do |column|
      add_column :carts, column, :bigint
      add_index :carts, column
      add_foreign_key :carts, :professional_contacts,
        column: [ column, :shop_id, :professional_customer_id ], primary_key: [ :id, :shop_id, :professional_customer_id ]
    end
    add_check_constraint :carts,
      "professional_customer_id IS NOT NULL OR (ordering_contact_id IS NULL AND delivery_contact_id IS NULL AND billing_contact_id IS NULL)",
      name: "carts_professional_contacts_check"

    create_table :delivery_notes do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :order_id, null: false
      t.bigint :order_event_id, null: false
      t.bigint :professional_customer_id
      t.datetime :delivered_at, null: false
      t.jsonb :snapshot, null: false
      t.datetime :anonymized_at
      t.timestamps
    end
    add_index :delivery_notes, :order_id, unique: true
    add_index :delivery_notes, :order_event_id, unique: true
    add_index :delivery_notes, :professional_customer_id
    add_foreign_key :delivery_notes, :orders, column: [ :order_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :delivery_notes, :order_events,
      column: [ :order_event_id, :shop_id, :order_id ], primary_key: [ :id, :shop_id, :order_id ]
    add_foreign_key :delivery_notes, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ]
  end
end

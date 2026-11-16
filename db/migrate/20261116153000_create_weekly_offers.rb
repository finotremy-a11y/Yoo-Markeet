class CreateWeeklyOffers < ActiveRecord::Migration[8.1]
  def change
    create_table :weekly_offers do |t|
      t.bigint :shop_id, null: false
      t.bigint :created_by_id, null: false
      t.string :title, null: false
      t.text :body, null: false
      t.date :week_starts_on, null: false
      t.datetime :orders_close_at, null: false
      t.string :status, null: false, default: "draft"
      t.integer :revision, null: false, default: 0
      t.datetime :published_at
      t.timestamps
    end
    add_index :weekly_offers, [ :id, :shop_id ], unique: true
    add_index :weekly_offers, :shop_id
    add_index :weekly_offers, [ :shop_id, :status, :week_starts_on ]
    add_index :weekly_offers, :created_by_id
    add_foreign_key :weekly_offers, :shops
    add_foreign_key :weekly_offers, :users, column: :created_by_id
    add_check_constraint :weekly_offers, "status IN ('draft', 'published', 'closed')", name: "weekly_offers_status_check"
    add_check_constraint :weekly_offers, "revision >= 0", name: "weekly_offers_revision_check"
    add_check_constraint :weekly_offers, "(status = 'draft') = (published_at IS NULL)", name: "weekly_offers_publication_check"

    create_table :weekly_offer_items do |t|
      t.bigint :shop_id, null: false
      t.bigint :weekly_offer_id, null: false
      t.bigint :product_id, null: false
      t.timestamps
    end
    add_index :weekly_offer_items, [ :id, :shop_id ], unique: true
    add_index :weekly_offer_items, :shop_id
    add_index :weekly_offer_items, [ :weekly_offer_id, :product_id ], unique: true
    add_index :weekly_offer_items, [ :product_id, :shop_id ]
    add_foreign_key :weekly_offer_items, :shops
    add_foreign_key :weekly_offer_items, :weekly_offers, column: [ :weekly_offer_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :weekly_offer_items, :products, column: [ :product_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :weekly_offer_targets do |t|
      t.bigint :shop_id, null: false
      t.bigint :weekly_offer_id, null: false
      t.bigint :group_id, null: false
      t.timestamps
    end
    add_index :weekly_offer_targets, [ :id, :shop_id ], unique: true
    add_index :weekly_offer_targets, :shop_id
    add_index :weekly_offer_targets, [ :weekly_offer_id, :group_id ], unique: true
    add_index :weekly_offer_targets, [ :weekly_offer_id, :group_id, :shop_id ], unique: true, name: "index_weekly_offer_targets_on_offer_group_shop"
    add_index :weekly_offer_targets, [ :group_id, :shop_id, :weekly_offer_id ]
    add_foreign_key :weekly_offer_targets, :shops
    add_foreign_key :weekly_offer_targets, :weekly_offers, column: [ :weekly_offer_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :weekly_offer_targets, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]

    create_table :weekly_offer_events do |t|
      t.bigint :shop_id, null: false
      t.bigint :weekly_offer_id, null: false
      t.bigint :actor_id, null: false
      t.bigint :session_id, null: false
      t.string :action, null: false
      t.datetime :occurred_at, null: false
      t.string :idempotency_key, null: false
      t.jsonb :event_data, null: false, default: {}
      t.timestamps
    end
    add_index :weekly_offer_events, [ :id, :shop_id ], unique: true
    add_index :weekly_offer_events, :shop_id
    add_index :weekly_offer_events, [ :weekly_offer_id, :occurred_at, :id ], name: "index_weekly_offer_events_on_offer_time_id"
    add_index :weekly_offer_events, [ :weekly_offer_id, :idempotency_key ], unique: true, name: "index_weekly_offer_events_on_offer_key"
    add_index :weekly_offer_events, :actor_id
    add_index :weekly_offer_events, :session_id
    add_foreign_key :weekly_offer_events, :shops
    add_foreign_key :weekly_offer_events, :weekly_offers, column: [ :weekly_offer_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :weekly_offer_events, :users, column: :actor_id
  end
end

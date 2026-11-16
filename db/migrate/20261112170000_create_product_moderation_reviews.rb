class CreateProductModerationReviews < ActiveRecord::Migration[8.1]
  def change
    create_table :product_moderation_reviews do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.references :product_moderation_event, null: false, foreign_key: true
      t.references :seller, null: false, foreign_key: { to_table: :users }
      t.string :reference, null: false
      t.string :status, null: false, default: "received"
      t.text :statement, null: false
      t.boolean :urgent, null: false, default: false
      t.date :acknowledgement_due_on, null: false
      t.datetime :acknowledged_at
      t.date :decision_due_on, null: false
      t.datetime :information_requested_at
      t.datetime :decided_at
      t.timestamps
    end
    add_index :product_moderation_reviews, :reference, unique: true
    add_index :product_moderation_reviews, :product_id, unique: true,
      where: "status NOT IN ('decided', 'superseded')", name: "index_open_product_moderation_reviews_on_product"
    add_index :product_moderation_reviews, [ :shop_id, :status, :urgent, :decision_due_on ],
      name: "index_product_moderation_reviews_queue"
    add_check_constraint :product_moderation_reviews, "status IN ('received', 'waiting_for_information', 'in_review', 'decided', 'superseded')",
      name: "product_moderation_reviews_status_check"

    create_table :product_moderation_review_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product_moderation_review, null: false, foreign_key: true, index: { name: "index_review_events_on_review_id" }
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :event_type, null: false
      t.text :message
      t.string :outcome
      t.date :deadline_on
      t.datetime :occurred_at, null: false
      t.timestamps
    end
    add_index :product_moderation_review_events, [ :product_moderation_review_id, :id ], name: "index_review_events_history"
  end
end

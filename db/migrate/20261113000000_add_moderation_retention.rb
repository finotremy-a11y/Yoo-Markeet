class AddModerationRetention < ActiveRecord::Migration[8.1]
  def change
    add_column :product_moderation_reviews, :closed_at, :datetime
    add_index :product_moderation_reviews, :closed_at
    add_column :product_moderation_events, :closed_at, :datetime
    add_index :product_moderation_events, :closed_at

    reversible do |direction|
      direction.up do
        execute <<~SQL
          UPDATE product_moderation_reviews
          SET closed_at = COALESCE(decided_at, updated_at)
          WHERE status IN ('decided', 'superseded') AND closed_at IS NULL
        SQL
      end
    end

    create_table :product_moderation_resolutions do |t|
      t.references :shop, null: false, foreign_key: true
      t.references :product, null: false, foreign_key: true
      t.references :product_moderation_review, foreign_key: true, index: { unique: true, name: "index_moderation_resolutions_on_review" }
      t.references :product_moderation_event, null: false, foreign_key: true
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :category, null: false
      t.string :outcome, null: false
      t.text :reason, null: false
      t.text :corrections
      t.datetime :decided_at, null: false
      t.timestamps
    end
    add_index :product_moderation_resolutions, :decided_at

    create_table :anonymized_moderation_decisions do |t|
      t.string :category, null: false
      t.string :decision, null: false
      t.integer :occurred_year, null: false
      t.timestamps
    end
  end
end

class CreateBillingEligibilityReviews < ActiveRecord::Migration[8.1]
  def up
    create_table :billing_eligibility_reviews do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_incident_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.jsonb :declaration, null: false
      t.uuid :request_key, null: false
      t.timestamps
    end
    add_foreign_key :billing_eligibility_reviews, :billing_incidents,
      column: [ :billing_incident_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_eligibility_review_incident"
    add_index :billing_eligibility_reviews, [ :shop_id, :billing_incident_id, :created_at, :id ],
      name: "index_billing_eligibility_reviews_on_incident"
    add_index :billing_eligibility_reviews, [ :shop_id, :request_key ], unique: true,
      name: "index_billing_eligibility_reviews_on_request"
    add_check_constraint :billing_eligibility_reviews, "jsonb_typeof(declaration) = 'object'",
      name: "billing_eligibility_reviews_declaration"
    execute <<~SQL
      CREATE TRIGGER billing_eligibility_reviews_immutable
      BEFORE UPDATE OR DELETE ON billing_eligibility_reviews
      FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end

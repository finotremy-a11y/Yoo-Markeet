class CreateBillingEligibilityDecisions < ActiveRecord::Migration[8.1]
  def up
    add_index :billing_eligibility_reviews, [ :id, :shop_id, :billing_incident_id ], unique: true,
      name: "index_billing_reviews_on_identity"
    create_table :billing_eligibility_decisions do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_incident_id, null: false
      t.bigint :billing_eligibility_review_id, null: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.string :outcome, null: false
      t.date :evidence_obtained_on, null: false
      t.string :accounting_evidence_reference, limit: 200
      t.date :accounting_confirmed_on
      t.date :evidence_expires_on
      t.uuid :request_key, null: false
      t.datetime :decided_at, null: false
      t.timestamps
    end
    add_foreign_key :billing_eligibility_decisions, :billing_eligibility_reviews,
      column: [ :billing_eligibility_review_id, :shop_id, :billing_incident_id ],
      primary_key: [ :id, :shop_id, :billing_incident_id ], name: "fk_billing_decision_review"
    add_index :billing_eligibility_decisions, [ :shop_id, :billing_incident_id, :decided_at, :id ],
      name: "index_billing_decisions_on_incident"
    add_index :billing_eligibility_decisions, [ :shop_id, :request_key ], unique: true,
      name: "index_billing_decisions_on_request"
    add_check_constraint :billing_eligibility_decisions, "outcome IN ('approved', 'rejected')",
      name: "billing_decisions_outcome"
    add_check_constraint :billing_eligibility_decisions,
      "outcome <> 'approved' OR (accounting_evidence_reference IS NOT NULL AND " \
      "length(btrim(accounting_evidence_reference)) > 0 AND accounting_confirmed_on IS NOT NULL)",
      name: "billing_decisions_approval_evidence"
    execute <<~SQL
      CREATE TRIGGER billing_eligibility_decisions_immutable
      BEFORE UPDATE OR DELETE ON billing_eligibility_decisions
      FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end

class LinkExecutionEligibilityDecisions < ActiveRecord::Migration[8.1]
  def up
    add_column :billing_eligibility_reviews, :recipient_digest, :string, limit: 64
    add_check_constraint :billing_eligibility_reviews,
      "recipient_digest IS NULL OR recipient_digest ~ '^[0-9a-f]{64}$'", name: "billing_review_recipient_digest"
    add_index :billing_eligibility_decisions, [ :id, :shop_id, :billing_incident_id ], unique: true,
      name: "index_billing_eligibility_decisions_identity"

    create_table :billing_execution_eligibility_evidences do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :billing_document_id, null: false
      t.bigint :billing_execution_authorization_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :billing_incident_id, null: false
      t.bigint :billing_eligibility_decision_id, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_execution_eligibility_evidences,
      [ :billing_execution_authorization_id, :billing_incident_id ], unique: true,
      name: "index_billing_execution_eligibility_incident"
    add_index :billing_execution_eligibility_evidences, :billing_email_delivery_id,
      name: "index_billing_execution_eligibility_delivery"
    add_index :billing_execution_eligibility_evidences, :billing_incident_id,
      name: "index_billing_execution_eligibility_incident_fk"
    add_index :billing_execution_eligibility_evidences, :billing_eligibility_decision_id,
      name: "index_billing_execution_eligibility_decision"
    add_foreign_key :billing_execution_eligibility_evidences, :billing_execution_authorizations,
      column: [ :billing_execution_authorization_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_execution_eligibility_auth"
    add_foreign_key :billing_execution_eligibility_evidences, :billing_email_deliveries,
      column: [ :billing_email_delivery_id, :shop_id, :billing_document_id ],
      primary_key: [ :id, :shop_id, :billing_document_id ], name: "fk_billing_execution_eligibility_delivery"
    add_foreign_key :billing_execution_eligibility_evidences, :billing_incidents,
      column: [ :billing_incident_id, :shop_id, :billing_email_delivery_id ],
      primary_key: [ :id, :shop_id, :billing_email_delivery_id ], name: "fk_billing_execution_eligibility_incident"
    add_foreign_key :billing_execution_eligibility_evidences, :billing_eligibility_decisions,
      column: [ :billing_eligibility_decision_id, :shop_id, :billing_incident_id ],
      primary_key: [ :id, :shop_id, :billing_incident_id ], name: "fk_billing_execution_eligibility_decision"
    execute "CREATE TRIGGER billing_execution_eligibility_evidences_immutable " \
      "BEFORE UPDATE OR DELETE ON billing_execution_eligibility_evidences " \
      "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end

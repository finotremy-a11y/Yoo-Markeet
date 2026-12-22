class CreateBillingEmailConsentAndEvaluations < ActiveRecord::Migration[8.1]
  def up
    create_table :billing_email_consent_events do |t|
      t.bigint :shop_id, null: false
      t.bigint :professional_customer_id, null: false
      t.bigint :professional_contact_id, null: false
      t.string :recipient_digest, limit: 64, null: false
      t.string :document_scope, null: false
      t.string :event_type, null: false
      t.datetime :effective_at, null: false
      t.string :validity_kind
      t.datetime :valid_until
      t.datetime :consented_at
      t.string :consent_text_version
      t.string :evidence_reference
      t.datetime :evidence_verified_at
      t.bigint :evidence_verified_by_id
      t.bigint :recorded_by_id, null: false
      t.uuid :request_key, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_email_consent_events, [ :shop_id, :request_key ], unique: true,
      name: "index_billing_email_consent_events_request"
    add_index :billing_email_consent_events,
      [ :shop_id, :professional_contact_id, :recipient_digest, :document_scope, :effective_at, :id ],
      name: "index_billing_email_consent_events_history"
    add_index :billing_email_consent_events,
      [ :id, :shop_id, :professional_customer_id, :professional_contact_id, :recipient_digest ], unique: true,
      name: "index_billing_email_consent_events_identity"
    add_foreign_key :billing_email_consent_events, :shops
    add_foreign_key :billing_email_consent_events, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_email_consent_customer"
    add_foreign_key :billing_email_consent_events, :professional_contacts,
      column: [ :professional_contact_id, :shop_id, :professional_customer_id ],
      primary_key: [ :id, :shop_id, :professional_customer_id ], name: "fk_billing_email_consent_contact"
    add_foreign_key :billing_email_consent_events, :users, column: :recorded_by_id
    add_foreign_key :billing_email_consent_events, :users, column: :evidence_verified_by_id,
      name: "fk_billing_email_consent_verifier"
    add_check_constraint :billing_email_consent_events,
      "recipient_digest ~ '^[0-9a-f]{64}$'", name: "billing_email_consent_digest"
    add_check_constraint :billing_email_consent_events,
      "document_scope IN ('invoice', 'credit', 'invoice_and_credit')", name: "billing_email_consent_scope"
    add_check_constraint :billing_email_consent_events,
      "event_type IN ('granted', 'withdrawn')", name: "billing_email_consent_event_type"
    add_check_constraint :billing_email_consent_events,
      "(event_type = 'granted' AND consented_at IS NOT NULL AND consented_at <= effective_at " \
      "AND consent_text_version IS NOT NULL AND length(trim(consent_text_version)) > 0 " \
      "AND evidence_reference IS NOT NULL AND length(trim(evidence_reference)) > 0 " \
      "AND evidence_verified_at IS NOT NULL AND evidence_verified_by_id IS NOT NULL " \
      "AND evidence_verified_at >= consented_at " \
      "AND ((validity_kind = 'no_expiry' AND valid_until IS NULL) " \
      "OR (validity_kind = 'expires' AND valid_until > consented_at))) " \
      "OR (event_type = 'withdrawn' AND consented_at IS NULL AND validity_kind IS NULL " \
      "AND valid_until IS NULL AND consent_text_version IS NULL AND evidence_reference IS NULL " \
      "AND evidence_verified_at IS NULL AND evidence_verified_by_id IS NULL)",
      name: "billing_email_consent_event_details"
    execute "CREATE TRIGGER billing_email_consent_events_immutable " \
      "BEFORE UPDATE OR DELETE ON public.billing_email_consent_events " \
      "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"

    create_table :billing_email_channel_evaluations do |t|
      t.bigint :shop_id, null: false
      t.bigint :billing_document_id, null: false
      t.bigint :billing_email_delivery_id, null: false
      t.bigint :professional_customer_id, null: false
      t.bigint :professional_contact_id, null: false
      t.bigint :billing_email_consent_event_id
      t.string :recipient_digest, limit: 64, null: false
      t.string :stage, null: false
      t.string :decision, null: false
      t.string :reason_code
      t.string :policy_version, null: false
      t.date :issuer_deadline_on
      t.datetime :evaluated_at, null: false
      t.datetime :created_at, null: false
    end
    add_index :billing_email_channel_evaluations, [ :billing_email_delivery_id, :stage ], unique: true,
      name: "index_billing_email_channel_evaluations_step"
    add_index :billing_email_channel_evaluations, [ :shop_id, :evaluated_at ],
      name: "index_billing_email_channel_evaluations_history"
    add_foreign_key :billing_email_channel_evaluations, :shops
    add_foreign_key :billing_email_channel_evaluations, :billing_documents,
      column: [ :billing_document_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_email_channel_evaluation_document"
    add_foreign_key :billing_email_channel_evaluations, :billing_email_deliveries,
      column: :billing_email_delivery_id, name: "fk_billing_email_channel_evaluation_delivery"
    add_foreign_key :billing_email_channel_evaluations, :professional_contacts,
      column: [ :professional_contact_id, :shop_id, :professional_customer_id ],
      primary_key: [ :id, :shop_id, :professional_customer_id ],
      name: "fk_billing_email_channel_evaluation_contact"
    add_foreign_key :billing_email_channel_evaluations, :professional_customers,
      column: [ :professional_customer_id, :shop_id ], primary_key: [ :id, :shop_id ],
      name: "fk_billing_email_channel_evaluation_customer"
    add_foreign_key :billing_email_channel_evaluations, :billing_email_consent_events,
      column: [ :billing_email_consent_event_id, :shop_id, :professional_customer_id,
        :professional_contact_id, :recipient_digest ],
      primary_key: [ :id, :shop_id, :professional_customer_id, :professional_contact_id, :recipient_digest ],
      name: "fk_billing_email_channel_evaluation_consent"
    add_check_constraint :billing_email_channel_evaluations,
      "recipient_digest ~ '^[0-9a-f]{64}$'", name: "billing_email_channel_evaluation_digest"
    add_check_constraint :billing_email_channel_evaluations,
      "stage IN ('request', 'pre_transport')", name: "billing_email_channel_evaluation_stage"
    add_check_constraint :billing_email_channel_evaluations,
      "(decision = 'allowed' AND reason_code IS NULL AND billing_email_consent_event_id IS NOT NULL) " \
      "OR (decision = 'blocked' AND reason_code IS NOT NULL AND length(trim(reason_code)) > 0)",
      name: "billing_email_channel_evaluation_decision"
    execute "CREATE TRIGGER billing_email_channel_evaluations_immutable " \
      "BEFORE UPDATE OR DELETE ON public.billing_email_channel_evaluations " \
      "FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
    execute <<~SQL
      CREATE FUNCTION public.validate_billing_email_channel_evaluation_identity() RETURNS trigger
      LANGUAGE plpgsql
      AS $function$
      DECLARE delivery_row record;
      BEGIN
        SELECT shop_id, billing_document_id, professional_customer_id, professional_contact_id, recipient_digest
          INTO delivery_row FROM public.billing_email_deliveries WHERE id = NEW.billing_email_delivery_id;
        IF NOT FOUND OR delivery_row.shop_id <> NEW.shop_id OR
            delivery_row.billing_document_id <> NEW.billing_document_id OR
            delivery_row.professional_customer_id <> NEW.professional_customer_id OR
            delivery_row.professional_contact_id <> NEW.professional_contact_id OR
            delivery_row.recipient_digest <> NEW.recipient_digest THEN
          RAISE EXCEPTION 'billing email channel evaluation identity mismatch' USING ERRCODE = '23503';
        END IF;
        RETURN NEW;
      END;
      $function$
    SQL
    execute "CREATE TRIGGER billing_email_channel_evaluation_identity " \
      "BEFORE INSERT ON public.billing_email_channel_evaluations " \
      "FOR EACH ROW EXECUTE FUNCTION validate_billing_email_channel_evaluation_identity()"
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end

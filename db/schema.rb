# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_16_130000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "btree_gist"
  enable_extension "pg_catalog.plpgsql"

  create_table "account_assistance_requests", force: :cascade do |t|
    t.string "contact_email", null: false
    t.string "status", default: "received", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "closed_at"
    t.index ["closed_at"], name: "index_account_assistance_requests_on_closed_at"
    t.index ["contact_email", "created_at"], name: "idx_on_contact_email_created_at_fee5bbb86a"
  end

  create_table "account_email_deliveries", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "purpose", null: false
    t.datetime "created_at", null: false
    t.index ["user_id", "purpose", "created_at"], name: "index_account_email_deliveries_for_rate_limit"
    t.index ["user_id"], name: "index_account_email_deliveries_on_user_id"
  end

  create_table "account_mail_deliveries", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.uuid "request_key", null: false
    t.string "kind", null: false
    t.string "recipient_role", null: false
    t.text "recipient", null: false
    t.text "token"
    t.string "token_digest"
    t.text "details", null: false
    t.datetime "expires_at"
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "attempted_at"
    t.datetime "next_attempt_at"
    t.string "last_error_code", limit: 100
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["attempted_at"], name: "index_account_mail_deliveries_sending", where: "((status)::text = 'sending'::text)"
    t.index ["next_attempt_at"], name: "index_account_mail_deliveries_pending", where: "((status)::text = 'pending'::text)"
    t.index ["request_key", "kind", "recipient_role"], name: "index_account_mail_deliveries_on_request", unique: true
    t.index ["token_digest"], name: "index_account_mail_deliveries_on_token_digest", unique: true, where: "(token_digest IS NOT NULL)"
    t.index ["user_id", "kind", "created_at"], name: "idx_on_user_id_kind_created_at_6fa538c49e"
    t.check_constraint "(kind::text = ANY (ARRAY['email_verification'::character varying::text, 'email_change_confirmation'::character varying::text, 'secondary_email_confirmation'::character varying::text, 'password_reset'::character varying::text])) AND token IS NOT NULL AND token_digest IS NOT NULL AND token_digest::text ~ '^[0-9a-f]{64}$'::text AND expires_at IS NOT NULL OR (kind::text <> ALL (ARRAY['email_verification'::character varying::text, 'email_change_confirmation'::character varying::text, 'secondary_email_confirmation'::character varying::text, 'password_reset'::character varying::text])) AND token IS NULL AND token_digest IS NULL", name: "account_mail_deliveries_token"
    t.check_constraint "(status::text = 'pending'::text) = (next_attempt_at IS NOT NULL)", name: "account_mail_deliveries_schedule"
    t.check_constraint "attempts >= 0", name: "account_mail_deliveries_attempts"
    t.check_constraint "kind::text = 'email_verification'::text AND recipient_role::text = 'primary'::text OR kind::text = 'email_change_confirmation'::text AND recipient_role::text = 'pending_primary'::text OR kind::text = 'email_change_alert'::text AND (recipient_role::text = ANY (ARRAY['primary'::character varying::text, 'secondary'::character varying::text])) OR kind::text = 'email_change_completed'::text AND (recipient_role::text = ANY (ARRAY['former_primary'::character varying::text, 'secondary'::character varying::text])) OR kind::text = 'secondary_email_confirmation'::text AND recipient_role::text = 'pending_secondary'::text OR kind::text = 'secondary_email_alert'::text AND (recipient_role::text = ANY (ARRAY['former_secondary'::character varying::text, 'primary'::character varying::text])) OR kind::text = 'secondary_email_added'::text AND (recipient_role::text = ANY (ARRAY['primary'::character varying::text, 'secondary'::character varying::text])) OR kind::text = 'password_reset'::text AND recipient_role::text = 'primary'::text", name: "account_mail_deliveries_recipient_role"
    t.check_constraint "kind::text = ANY (ARRAY['email_verification'::character varying::text, 'email_change_confirmation'::character varying::text, 'email_change_alert'::character varying::text, 'email_change_completed'::character varying::text, 'secondary_email_confirmation'::character varying::text, 'secondary_email_alert'::character varying::text, 'secondary_email_added'::character varying::text, 'password_reset'::character varying::text])", name: "account_mail_deliveries_kind"
    t.check_constraint "status::text = 'pending'::text OR attempted_at IS NOT NULL AND attempts > 0", name: "account_mail_deliveries_attempted"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'suppressed'::character varying::text, 'failed'::character varying::text, 'unknown'::character varying::text])", name: "account_mail_deliveries_status"
  end

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "admin_support_realtime_grants", force: :cascade do |t|
    t.bigint "session_id", null: false
    t.bigint "conversation_id", null: false
    t.bigint "generation", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["conversation_id"], name: "index_admin_support_realtime_grants_on_conversation_id"
    t.index ["expires_at"], name: "index_admin_support_realtime_grants_on_expires_at"
    t.index ["session_id", "conversation_id"], name: "index_admin_support_realtime_grants_on_session_and_conversation", unique: true
    t.index ["session_id"], name: "index_admin_support_realtime_grants_on_session_id"
  end

  create_table "anonymized_moderation_decisions", force: :cascade do |t|
    t.string "category", null: false
    t.string "decision", null: false
    t.integer "occurred_year", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "billing_accounting_period_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_accounting_period_id", null: false
    t.bigint "actor_id", null: false
    t.string "action", null: false
    t.date "previous_closed_on"
    t.date "closed_on", null: false
    t.string "reason", null: false
    t.string "evidence_reference", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_billing_accounting_period_events_on_actor_id"
    t.index ["billing_accounting_period_id", "shop_id"], name: "index_billing_period_event_period"
    t.index ["shop_id"], name: "index_billing_accounting_period_events_on_shop_id"
    t.check_constraint "(action::text = ANY (ARRAY['close'::character varying, 'correct'::character varying]::text[])) AND length(TRIM(BOTH FROM reason)) > 0 AND length(TRIM(BOTH FROM evidence_reference)) > 0", name: "billing_period_event_content"
  end

  create_table "billing_accounting_periods", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_issuer_id", null: false
    t.date "starts_on", null: false
    t.date "closed_on"
    t.datetime "confirmed_at"
    t.bigint "confirmed_by_id"
    t.string "evidence_reference"
    t.string "change_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_issuer_id", "starts_on"], name: "index_billing_period_start", unique: true
    t.index ["confirmed_by_id"], name: "index_billing_accounting_periods_on_confirmed_by_id"
    t.index ["id", "shop_id"], name: "index_billing_period_identity", unique: true
    t.index ["shop_id"], name: "index_billing_accounting_periods_on_shop_id"
    t.check_constraint "closed_on IS NULL AND confirmed_at IS NULL AND confirmed_by_id IS NULL AND evidence_reference IS NULL OR closed_on IS NOT NULL AND closed_on >= starts_on AND confirmed_at IS NOT NULL AND confirmed_by_id IS NOT NULL AND evidence_reference IS NOT NULL AND length(TRIM(BOTH FROM evidence_reference)) > 0 AND change_reason IS NOT NULL AND length(TRIM(BOTH FROM change_reason)) > 0", name: "billing_period_closure"
    t.exclusion_constraint "billing_issuer_id WITH =, daterange(starts_on, closed_on, '[]'::text) WITH &&", where: "closed_on IS NOT NULL", using: :gist, name: "billing_period_no_overlap"
  end

  create_table "billing_credit_fees", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "original_invoice_id", null: false
    t.bigint "billing_invoice_fee_id", null: false
    t.string "document_kind", default: "credit", null: false
    t.bigint "base_cents", null: false
    t.bigint "commercial_cents", null: false
    t.jsonb "data", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_document_id", "billing_invoice_fee_id"], name: "index_billing_credit_fee_unique", unique: true
    t.index ["billing_document_id", "shop_id", "original_invoice_id", "document_kind"], name: "index_billing_credit_fee_document_fk"
    t.index ["billing_invoice_fee_id", "shop_id", "original_invoice_id"], name: "index_billing_credit_fee_original_fk"
    t.index ["shop_id"], name: "index_billing_credit_fees_on_shop_id"
    t.check_constraint "document_kind::text = 'credit'::text AND base_cents >= 0 AND commercial_cents >= 0 AND (base_cents > 0 OR commercial_cents > 0) AND jsonb_typeof(data) = 'object'::text", name: "billing_credit_fee_content"
  end

  create_table "billing_credit_lines", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "original_invoice_id", null: false
    t.bigint "billing_invoice_line_id", null: false
    t.string "document_kind", default: "credit", null: false
    t.decimal "quantity", null: false
    t.bigint "base_cents", null: false
    t.bigint "commercial_cents", null: false
    t.jsonb "data", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_document_id", "billing_invoice_line_id"], name: "index_billing_credit_line_unique", unique: true
    t.index ["billing_document_id", "shop_id", "original_invoice_id", "document_kind"], name: "index_billing_credit_line_document_fk"
    t.index ["billing_invoice_line_id", "shop_id", "original_invoice_id"], name: "index_billing_credit_line_original_fk"
    t.index ["shop_id"], name: "index_billing_credit_lines_on_shop_id"
    t.check_constraint "document_kind::text = 'credit'::text AND quantity > 0::numeric AND quantity <= 1000000000::numeric AND quantity = trunc(quantity, 3) AND base_cents >= 0 AND commercial_cents >= 0 AND jsonb_typeof(data) = 'object'::text", name: "billing_credit_line_content"
  end

  create_table "billing_delivery_observations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.string "kind", null: false
    t.string "source_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_id", "billing_email_delivery_id", "kind", "source_key"], name: "index_billing_observations_on_source", unique: true
    t.index ["shop_id"], name: "index_billing_delivery_observations_on_shop_id"
    t.check_constraint "kind::text = ANY (ARRAY['job_failed'::character varying, 'delivery_uncertain'::character varying]::text[])", name: "billing_observations_kind"
  end

  create_table "billing_delivery_reconciliations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_incident_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.bigint "billing_email_delivery_event_id"
    t.bigint "actor_id", null: false
    t.string "outcome", null: false
    t.string "evidence_reference", limit: 200
    t.bigint "observation_watermark", null: false
    t.uuid "request_key", null: false
    t.datetime "decided_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_billing_delivery_reconciliations_on_actor_id"
    t.index ["id", "shop_id", "billing_email_delivery_id"], name: "index_billing_reconciliations_delivery_identity", unique: true
    t.index ["shop_id", "billing_email_delivery_id", "decided_at", "id"], name: "index_billing_reconciliations_on_delivery"
    t.index ["shop_id", "request_key"], name: "index_billing_reconciliations_on_request", unique: true
    t.index ["shop_id"], name: "index_billing_delivery_reconciliations_on_shop_id"
    t.check_constraint "observation_watermark >= 0", name: "billing_reconciliations_watermark"
    t.check_constraint "outcome::text = ANY (ARRAY['accepted'::character varying, 'not_sent'::character varying, 'indeterminate'::character varying]::text[])", name: "billing_reconciliations_outcome"
  end

  create_table "billing_document_deliveries", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "delivery_note_id", null: false
    t.string "document_kind", default: "invoice", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_document_id", "shop_id", "delivery_note_id"], name: "index_billing_delivery_identity", unique: true
    t.index ["billing_document_id", "shop_id", "document_kind"], name: "index_billing_delivery_document_fk"
    t.index ["shop_id", "delivery_note_id"], name: "index_billing_one_invoice_per_note", unique: true
    t.index ["shop_id"], name: "index_billing_document_deliveries_on_shop_id"
    t.check_constraint "document_kind::text = 'invoice'::text", name: "billing_delivery_invoice_only"
  end

  create_table "billing_document_files", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.string "kind", null: false
    t.string "media_type", null: false
    t.binary "content", null: false
    t.bigint "byte_size", null: false
    t.string "sha256", null: false
    t.datetime "created_at", null: false
    t.index ["billing_document_id", "kind"], name: "index_billing_file_kind", unique: true
    t.index ["billing_document_id", "shop_id"], name: "index_billing_file_document_fk"
    t.index ["billing_document_id"], name: "index_billing_document_single_original_file", unique: true, where: "((kind)::text = ANY (ARRAY[('original_pdf'::character varying)::text, ('synthetic_original_pdf'::character varying)::text, ('definitive_original_pdf'::character varying)::text]))"
    t.index ["id", "shop_id", "billing_document_id"], name: "index_billing_document_files_identity", unique: true
    t.index ["shop_id"], name: "index_billing_document_files_on_shop_id"
    t.check_constraint "((kind::text = ANY (ARRAY['specimen_pdf'::character varying::text, 'original_pdf'::character varying::text, 'synthetic_original_pdf'::character varying::text, 'definitive_original_pdf'::character varying::text])) AND media_type::text = 'application/pdf'::text OR kind::text = 'synthetic_payload'::text AND media_type::text = 'application/octet-stream'::text) AND byte_size >= 1 AND byte_size <= 10485760 AND byte_size = octet_length(content) AND sha256::text = encode(sha256(content), 'hex'::text)", name: "billing_document_file_content"
  end

  create_table "billing_documents", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_issuer_id", null: false
    t.bigint "invoice_draft_id"
    t.bigint "invoice_draft_version_id"
    t.bigint "original_invoice_id"
    t.string "original_kind"
    t.string "kind", null: false
    t.bigint "number", null: false
    t.uuid "request_key", null: false
    t.bigint "amount_cents", null: false
    t.jsonb "snapshot", null: false
    t.jsonb "fiscal_snapshot", null: false
    t.jsonb "issuer_snapshot", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.date "issued_on"
    t.jsonb "legal_snapshot"
    t.index ["billing_issuer_id", "issued_on"], name: "index_billing_document_period"
    t.index ["billing_issuer_id", "number"], name: "index_billing_documents_on_billing_issuer_id_and_number", unique: true
    t.index ["billing_issuer_id"], name: "index_billing_documents_on_billing_issuer_id"
    t.index ["id", "shop_id", "kind"], name: "index_billing_documents_kind_identity", unique: true
    t.index ["id", "shop_id", "original_invoice_id", "kind"], name: "index_billing_credit_identity", unique: true
    t.index ["id", "shop_id"], name: "index_billing_documents_on_id_and_shop_id", unique: true
    t.index ["invoice_draft_id", "shop_id"], name: "index_billing_documents_draft_fk"
    t.index ["invoice_draft_version_id", "shop_id", "invoice_draft_id"], name: "index_billing_documents_version_fk"
    t.index ["original_invoice_id", "shop_id", "original_kind"], name: "index_billing_documents_original_fk"
    t.index ["shop_id", "invoice_draft_id"], name: "index_billing_one_invoice_per_draft", unique: true, where: "((kind)::text = 'invoice'::text)"
    t.index ["shop_id", "request_key"], name: "index_billing_documents_on_shop_id_and_request_key", unique: true
    t.index ["shop_id"], name: "index_billing_documents_on_shop_id"
    t.check_constraint "number > 0 AND amount_cents > 0 AND jsonb_typeof(snapshot) = 'object'::text AND jsonb_typeof(fiscal_snapshot) = 'object'::text AND jsonb_typeof(issuer_snapshot) = 'object'::text AND (kind::text = 'invoice'::text AND invoice_draft_id IS NOT NULL AND invoice_draft_version_id IS NOT NULL AND original_invoice_id IS NULL AND original_kind IS NULL OR kind::text = 'credit'::text AND invoice_draft_id IS NULL AND invoice_draft_version_id IS NULL AND original_invoice_id IS NOT NULL AND original_kind IS NOT NULL AND original_kind::text = 'invoice'::text)", name: "billing_documents_content"
  end

  add_check_constraint "billing_documents", "issued_on IS NOT NULL", name: "billing_document_issued_on", validate: false
  add_check_constraint "billing_documents", "legal_snapshot IS NOT NULL AND jsonb_typeof(legal_snapshot) = 'object'::text", name: "billing_document_legal_snapshot", validate: false

  create_table "billing_eligibility_decisions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_incident_id", null: false
    t.bigint "billing_eligibility_review_id", null: false
    t.bigint "actor_id", null: false
    t.string "outcome", null: false
    t.date "evidence_obtained_on", null: false
    t.string "accounting_evidence_reference", limit: 200
    t.date "accounting_confirmed_on"
    t.date "evidence_expires_on"
    t.uuid "request_key", null: false
    t.datetime "decided_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_billing_eligibility_decisions_on_actor_id"
    t.index ["id", "shop_id", "billing_incident_id"], name: "index_billing_eligibility_decisions_identity", unique: true
    t.index ["shop_id", "billing_incident_id", "decided_at", "id"], name: "index_billing_decisions_on_incident"
    t.index ["shop_id", "request_key"], name: "index_billing_decisions_on_request", unique: true
    t.index ["shop_id"], name: "index_billing_eligibility_decisions_on_shop_id"
    t.check_constraint "outcome::text <> 'approved'::text OR accounting_evidence_reference IS NOT NULL AND length(btrim(accounting_evidence_reference::text)) > 0 AND accounting_confirmed_on IS NOT NULL", name: "billing_decisions_approval_evidence"
    t.check_constraint "outcome::text = ANY (ARRAY['approved'::character varying, 'rejected'::character varying]::text[])", name: "billing_decisions_outcome"
  end

  create_table "billing_eligibility_reviews", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_incident_id", null: false
    t.bigint "actor_id", null: false
    t.jsonb "declaration", null: false
    t.uuid "request_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "recipient_digest", limit: 64
    t.index ["actor_id"], name: "index_billing_eligibility_reviews_on_actor_id"
    t.index ["id", "shop_id", "billing_incident_id"], name: "index_billing_reviews_on_identity", unique: true
    t.index ["shop_id", "billing_incident_id", "created_at", "id"], name: "index_billing_eligibility_reviews_on_incident"
    t.index ["shop_id", "request_key"], name: "index_billing_eligibility_reviews_on_request", unique: true
    t.index ["shop_id"], name: "index_billing_eligibility_reviews_on_shop_id"
    t.check_constraint "jsonb_typeof(declaration) = 'object'::text", name: "billing_eligibility_reviews_declaration"
    t.check_constraint "recipient_digest IS NULL OR recipient_digest::text ~ '^[0-9a-f]{64}$'::text", name: "billing_review_recipient_digest"
  end

  create_table "billing_email_channel_evaluations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.bigint "professional_customer_id", null: false
    t.bigint "professional_contact_id", null: false
    t.bigint "billing_email_consent_event_id"
    t.string "recipient_digest", limit: 64, null: false
    t.string "stage", null: false
    t.string "decision", null: false
    t.string "reason_code"
    t.string "policy_version", null: false
    t.date "issuer_deadline_on"
    t.datetime "evaluated_at", null: false
    t.datetime "created_at", null: false
    t.index ["billing_email_delivery_id", "stage"], name: "index_billing_email_channel_evaluations_step", unique: true
    t.index ["shop_id", "evaluated_at"], name: "index_billing_email_channel_evaluations_history"
    t.check_constraint "decision::text = 'allowed'::text AND reason_code IS NULL AND billing_email_consent_event_id IS NOT NULL OR decision::text = 'blocked'::text AND reason_code IS NOT NULL AND length(TRIM(BOTH FROM reason_code)) > 0", name: "billing_email_channel_evaluation_decision"
    t.check_constraint "recipient_digest::text ~ '^[0-9a-f]{64}$'::text", name: "billing_email_channel_evaluation_digest"
    t.check_constraint "stage IN ('request', 'pre_transport')", name: "billing_email_channel_evaluation_stage"
  end

  create_table "billing_email_consent_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "professional_customer_id", null: false
    t.bigint "professional_contact_id", null: false
    t.string "recipient_digest", limit: 64, null: false
    t.string "document_scope", null: false
    t.string "event_type", null: false
    t.datetime "effective_at", null: false
    t.string "validity_kind"
    t.datetime "valid_until"
    t.datetime "consented_at"
    t.string "consent_text_version"
    t.string "evidence_reference"
    t.datetime "evidence_verified_at"
    t.bigint "evidence_verified_by_id"
    t.bigint "recorded_by_id", null: false
    t.uuid "request_key", null: false
    t.datetime "created_at", null: false
    t.index ["id", "shop_id", "professional_customer_id", "professional_contact_id", "recipient_digest"], name: "index_billing_email_consent_events_identity", unique: true
    t.index ["shop_id", "professional_contact_id", "recipient_digest", "document_scope", "effective_at", "id"], name: "index_billing_email_consent_events_history"
    t.index ["shop_id", "request_key"], name: "index_billing_email_consent_events_request", unique: true
    t.check_constraint "document_scope IN ('invoice', 'credit', 'invoice_and_credit')", name: "billing_email_consent_scope"
    t.check_constraint "event_type::text = 'granted'::text AND consented_at IS NOT NULL AND consented_at <= effective_at AND consent_text_version IS NOT NULL AND length(TRIM(BOTH FROM consent_text_version)) > 0 AND evidence_reference IS NOT NULL AND length(TRIM(BOTH FROM evidence_reference)) > 0 AND evidence_verified_at IS NOT NULL AND evidence_verified_by_id IS NOT NULL AND evidence_verified_at >= consented_at AND (validity_kind::text = 'no_expiry'::text AND valid_until IS NULL OR validity_kind::text = 'expires'::text AND valid_until > consented_at) OR event_type::text = 'withdrawn'::text AND consented_at IS NULL AND validity_kind IS NULL AND valid_until IS NULL AND consent_text_version IS NULL AND evidence_reference IS NULL AND evidence_verified_at IS NULL AND evidence_verified_by_id IS NULL", name: "billing_email_consent_event_details"
    t.check_constraint "event_type IN ('granted', 'withdrawn')", name: "billing_email_consent_event_type"
    t.check_constraint "recipient_digest::text ~ '^[0-9a-f]{64}$'::text", name: "billing_email_consent_digest"
  end

  create_table "billing_email_deliveries", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "billing_document_file_id", null: false
    t.bigint "professional_customer_id", null: false
    t.bigint "professional_contact_id", null: false
    t.bigint "actor_id", null: false
    t.uuid "request_key", null: false
    t.string "recipient_digest", limit: 64, null: false
    t.jsonb "eligibility", null: false
    t.string "status", default: "pending", null: false
    t.datetime "attempted_at"
    t.string "last_error_code", limit: 100
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "request_session_id"
    t.bigint "shop_context_version"
    t.datetime "recipient_confirmed_at"
    t.uuid "correlation_id"
    t.string "resend_email_id", limit: 255
    t.index ["actor_id"], name: "index_billing_email_deliveries_on_actor_id"
    t.index ["billing_document_file_id", "shop_id", "billing_document_id"], name: "index_billing_email_deliveries_file_fk"
    t.index ["billing_document_id", "shop_id"], name: "index_billing_email_deliveries_document_fk"
    t.index ["correlation_id"], name: "index_billing_email_deliveries_on_correlation_id", unique: true
    t.index ["id", "shop_id", "billing_document_id"], name: "index_billing_email_deliveries_document_identity", unique: true
    t.index ["id", "shop_id"], name: "index_billing_email_deliveries_on_id_and_shop_id", unique: true
    t.index ["professional_contact_id", "shop_id", "professional_customer_id"], name: "index_billing_email_deliveries_contact_fk"
    t.index ["professional_customer_id", "shop_id"], name: "index_billing_email_deliveries_customer_fk"
    t.index ["request_session_id"], name: "index_billing_email_deliveries_on_request_session_id"
    t.index ["resend_email_id"], name: "index_billing_email_deliveries_on_resend_email_id", unique: true
    t.index ["shop_id", "request_key"], name: "index_billing_email_deliveries_request", unique: true
    t.index ["shop_id", "status"], name: "index_billing_email_deliveries_on_shop_id_and_status"
    t.index ["shop_id"], name: "index_billing_email_deliveries_on_shop_id"
    t.check_constraint "correlation_id IS NULL AND request_session_id IS NULL AND shop_context_version IS NULL AND recipient_confirmed_at IS NULL AND resend_email_id IS NULL OR correlation_id IS NOT NULL AND shop_context_version IS NOT NULL AND recipient_confirmed_at IS NOT NULL", name: "billing_email_resend_identity"
    t.check_constraint "jsonb_typeof(eligibility) = 'object'::text", name: "billing_email_deliveries_eligibility"
    t.check_constraint "recipient_digest::text ~ '^[0-9a-f]{64}$'::text", name: "billing_email_deliveries_recipient_digest"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'simulating'::character varying::text, 'simulated_accepted'::character varying::text, 'simulated_unknown'::character varying::text, 'simulated_failed'::character varying::text, 'blocked'::character varying::text])", name: "billing_email_deliveries_status"
  end

  create_table "billing_email_delivery_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.string "provider_event_id", limit: 255, null: false
    t.string "provider_email_id", limit: 255, null: false
    t.string "event_type", limit: 30, null: false
    t.string "payload_digest", limit: 64, null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_email_delivery_id", "shop_id"], name: "index_billing_email_events_delivery"
    t.index ["id", "shop_id", "billing_email_delivery_id"], name: "index_billing_email_events_on_identity", unique: true
    t.index ["provider_event_id"], name: "index_billing_email_delivery_events_on_provider_event_id", unique: true
    t.index ["shop_id"], name: "index_billing_email_delivery_events_on_shop_id"
    t.check_constraint "event_type::text = ANY (ARRAY['email.sent'::character varying::text, 'email.delivered'::character varying::text, 'email.opened'::character varying::text, 'email.bounced'::character varying::text, 'email.failed'::character varying::text])", name: "billing_email_events_type"
    t.check_constraint "payload_digest::text ~ '^[0-9a-f]{64}$'::text", name: "billing_email_events_payload_digest"
  end

  create_table "billing_execution_authorizations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.bigint "predecessor_delivery_id"
    t.datetime "created_at", null: false
    t.index ["billing_email_delivery_id"], name: "index_billing_execution_authorizations_delivery", unique: true
    t.index ["id", "shop_id", "billing_document_id", "billing_email_delivery_id"], name: "index_billing_execution_authorizations_full_identity", unique: true
    t.index ["id", "shop_id", "billing_document_id"], name: "index_billing_execution_authorizations_identity", unique: true
    t.index ["predecessor_delivery_id"], name: "index_billing_execution_authorizations_predecessor", unique: true
    t.index ["shop_id"], name: "index_billing_execution_authorizations_on_shop_id"
    t.check_constraint "predecessor_delivery_id IS NULL OR predecessor_delivery_id <> billing_email_delivery_id", name: "billing_execution_distinct_predecessor"
  end

  create_table "billing_execution_eligibility_evidences", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "billing_execution_authorization_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.bigint "billing_incident_id", null: false
    t.bigint "billing_eligibility_decision_id", null: false
    t.datetime "created_at", null: false
    t.index ["billing_eligibility_decision_id"], name: "index_billing_execution_eligibility_decision"
    t.index ["billing_email_delivery_id"], name: "index_billing_execution_eligibility_delivery"
    t.index ["billing_execution_authorization_id", "billing_incident_id"], name: "index_billing_execution_eligibility_incident", unique: true
    t.index ["billing_incident_id"], name: "index_billing_execution_eligibility_incident_fk"
    t.index ["shop_id"], name: "index_billing_execution_eligibility_evidences_on_shop_id"
  end

  create_table "billing_execution_evidences", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "billing_execution_authorization_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.bigint "billing_delivery_reconciliation_id", null: false
    t.datetime "created_at", null: false
    t.index ["billing_delivery_reconciliation_id"], name: "index_billing_execution_evidences_reconciliation"
    t.index ["billing_email_delivery_id"], name: "index_billing_execution_evidences_delivery"
    t.index ["billing_execution_authorization_id", "billing_delivery_reconciliation_id"], name: "index_billing_execution_evidence_decision", unique: true
    t.index ["shop_id"], name: "index_billing_execution_evidences_on_shop_id"
  end

  create_table "billing_incidents", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_email_delivery_id"
    t.bigint "billing_issuer_id"
    t.string "kind", null: false
    t.datetime "opened_at", null: false
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.string "resolution_reason", limit: 500
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_email_delivery_id", "shop_id"], name: "index_billing_incidents_delivery_fk"
    t.index ["id", "shop_id", "billing_email_delivery_id"], name: "index_billing_incidents_on_delivery_identity", unique: true
    t.index ["id", "shop_id"], name: "index_billing_incidents_on_id_and_shop_id", unique: true
    t.index ["resolved_by_id"], name: "index_billing_incidents_on_resolved_by_id"
    t.index ["shop_id", "billing_issuer_id"], name: "index_billing_incidents_issuer_fk"
    t.index ["shop_id", "kind", "billing_email_delivery_id"], name: "index_billing_incidents_open_delivery", unique: true, where: "((resolved_at IS NULL) AND (billing_email_delivery_id IS NOT NULL))"
    t.index ["shop_id", "kind", "billing_issuer_id"], name: "index_billing_incidents_open_issuer", unique: true, where: "((resolved_at IS NULL) AND (billing_issuer_id IS NOT NULL))"
    t.index ["shop_id"], name: "index_billing_incidents_on_shop_id"
    t.check_constraint "(kind::text = ANY (ARRAY['eligibility_expired'::character varying, 'delivery_uncertain'::character varying, 'job_failed'::character varying]::text[])) AND billing_email_delivery_id IS NOT NULL AND billing_issuer_id IS NULL OR kind::text = 'accounting_closure_unknown'::text AND billing_issuer_id IS NOT NULL AND billing_email_delivery_id IS NULL", name: "billing_incidents_source"
    t.check_constraint "resolved_at IS NULL AND resolved_by_id IS NULL AND resolution_reason IS NULL OR resolved_at IS NOT NULL AND resolution_reason IS NOT NULL AND length(TRIM(BOTH FROM resolution_reason)) > 0", name: "billing_incidents_resolution"
  end

  create_table "billing_invoice_fees", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "delivery_note_id", null: false
    t.bigint "actor_id", null: false
    t.string "allocation_key", null: false
    t.bigint "base_cents", null: false
    t.bigint "commercial_cents", null: false
    t.jsonb "data", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_billing_invoice_fees_on_actor_id"
    t.index ["billing_document_id", "delivery_note_id", "allocation_key"], name: "index_billing_invoice_fee_allocation", unique: true
    t.index ["billing_document_id", "shop_id", "delivery_note_id"], name: "index_billing_invoice_fee_delivery_fk"
    t.index ["id", "shop_id", "billing_document_id"], name: "index_billing_invoice_fee_identity", unique: true
    t.index ["shop_id"], name: "index_billing_invoice_fees_on_shop_id"
    t.check_constraint "base_cents >= 0 AND commercial_cents >= 0 AND (base_cents > 0 OR commercial_cents > 0) AND allocation_key::text ~ '[^[:space:]]'::text AND jsonb_typeof(data) = 'object'::text", name: "billing_invoice_fee_content"
  end

  create_table "billing_invoice_lines", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "delivery_note_id", null: false
    t.bigint "source_item_id", null: false
    t.decimal "quantity", null: false
    t.bigint "base_cents", null: false
    t.bigint "commercial_cents", null: false
    t.jsonb "data", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_document_id", "delivery_note_id", "source_item_id"], name: "index_billing_invoice_line_source", unique: true
    t.index ["billing_document_id", "shop_id", "delivery_note_id"], name: "index_billing_invoice_line_delivery_fk"
    t.index ["id", "shop_id", "billing_document_id"], name: "index_billing_invoice_line_identity", unique: true
    t.index ["shop_id"], name: "index_billing_invoice_lines_on_shop_id"
    t.check_constraint "quantity > 0::numeric AND quantity <= 1000000000::numeric AND quantity = trunc(quantity, 3) AND base_cents >= 0 AND commercial_cents >= 0 AND jsonb_typeof(data) = 'object'::text", name: "billing_invoice_line_content"
  end

  create_table "billing_issuer_shops", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_issuer_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["billing_issuer_id"], name: "index_billing_issuer_shops_on_billing_issuer_id"
    t.index ["shop_id", "billing_issuer_id"], name: "index_billing_issuer_shop_identity", unique: true
    t.index ["shop_id"], name: "index_billing_issuer_shop_unique", unique: true
    t.index ["shop_id"], name: "index_billing_issuer_shops_on_shop_id"
  end

  create_table "billing_issuers", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.string "legal_reference", null: false
    t.jsonb "legal_identity", null: false
    t.bigint "next_number", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id"], name: "index_billing_issuer_owner_identity", unique: true
    t.index ["legal_reference"], name: "index_billing_issuers_on_legal_reference", unique: true
    t.index ["shop_id"], name: "index_billing_issuers_on_shop_id"
    t.check_constraint "length(TRIM(BOTH FROM legal_reference)) > 0 AND jsonb_typeof(legal_identity) = 'object'::text AND legal_identity <> '{}'::jsonb AND next_number > 0", name: "billing_issuers_content"
  end

  create_table "billing_local_simulations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "billing_document_id", null: false
    t.bigint "billing_email_delivery_id", null: false
    t.bigint "billing_execution_authorization_id", null: false
    t.datetime "created_at", null: false
    t.index ["billing_email_delivery_id"], name: "index_billing_local_simulations_delivery", unique: true
    t.index ["billing_execution_authorization_id"], name: "index_billing_local_simulations_authorization", unique: true
    t.index ["shop_id"], name: "index_billing_local_simulations_on_shop_id"
  end

  create_table "cart_items", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "cart_id", null: false
    t.bigint "product_id", null: false
    t.decimal "quantity", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["cart_id", "product_id"], name: "index_cart_items_on_cart_id_and_product_id", unique: true
    t.index ["cart_id"], name: "index_cart_items_on_cart_id"
    t.index ["product_id"], name: "index_cart_items_on_product_id"
    t.index ["shop_id"], name: "index_cart_items_on_shop_id"
    t.check_constraint "quantity > 0::numeric AND quantity <= 999999999.999 AND quantity = trunc(quantity, 3) AND quantity <> 'NaN'::numeric", name: "cart_items_quantity_check"
  end

  create_table "carts", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "professional_customer_id"
    t.bigint "ordering_contact_id"
    t.bigint "delivery_contact_id"
    t.bigint "billing_contact_id"
    t.bigint "group_delivery_id"
    t.index ["billing_contact_id"], name: "index_carts_on_billing_contact_id"
    t.index ["delivery_contact_id"], name: "index_carts_on_delivery_contact_id"
    t.index ["group_delivery_id"], name: "index_carts_on_group_delivery_id"
    t.index ["id", "shop_id"], name: "index_carts_on_id_and_shop_id", unique: true
    t.index ["ordering_contact_id"], name: "index_carts_on_ordering_contact_id"
    t.index ["professional_customer_id"], name: "index_carts_on_professional_customer_id"
    t.index ["shop_id", "user_id"], name: "index_carts_on_shop_id_and_user_id", unique: true
    t.index ["shop_id"], name: "index_carts_on_shop_id"
    t.index ["user_id"], name: "index_carts_on_user_id"
    t.check_constraint "professional_customer_id IS NOT NULL OR ordering_contact_id IS NULL AND delivery_contact_id IS NULL AND billing_contact_id IS NULL", name: "carts_professional_contacts_check"
  end

  create_table "communication_delivery_pauses", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "communication_id", null: false
    t.bigint "paused_by_id"
    t.bigint "resumed_by_id"
    t.string "reason", null: false
    t.datetime "paused_at", null: false
    t.datetime "resumed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["communication_id"], name: "index_communication_delivery_pauses_on_communication_id"
    t.index ["communication_id"], name: "index_communication_delivery_pauses_open", unique: true, where: "(resumed_at IS NULL)"
    t.index ["paused_by_id"], name: "index_communication_delivery_pauses_on_paused_by_id"
    t.index ["resumed_by_id"], name: "index_communication_delivery_pauses_on_resumed_by_id"
    t.index ["shop_id"], name: "index_communication_delivery_pauses_on_shop_id"
    t.check_constraint "reason::text = ANY (ARRAY['permission_withdrawn'::character varying::text, 'account_suspended'::character varying::text, 'account_closed'::character varying::text, 'access_unavailable'::character varying::text])", name: "communication_delivery_pauses_reason_check"
    t.check_constraint "resumed_at IS NULL AND resumed_by_id IS NULL OR resumed_at IS NOT NULL AND resumed_by_id IS NOT NULL AND resumed_at >= paused_at", name: "communication_delivery_pauses_resumption_check"
  end

  create_table "communication_delivery_reconciliation_events", force: :cascade do |t|
    t.bigint "communication_recipient_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "shop_id"
    t.string "action", null: false
    t.string "previous_status", null: false
    t.string "resulting_status", null: false
    t.string "reason", limit: 500, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_communication_delivery_reconciliation_events_on_actor_id"
    t.index ["communication_recipient_id", "created_at", "id"], name: "index_communication_delivery_reconciliation_events_for_history"
    t.index ["communication_recipient_id"], name: "idx_on_communication_recipient_id_dd651f1839"
    t.index ["shop_id"], name: "index_communication_delivery_reconciliation_events_on_shop_id"
    t.check_constraint "previous_status::text = 'unknown'::text AND (action::text = 'confirm_delivered'::text AND resulting_status::text = 'sent'::text OR action::text = 'replay_confirmed_not_delivered'::text AND resulting_status::text = 'pending'::text) AND length(reason::text) >= 1 AND length(reason::text) <= 500", name: "communication_delivery_reconciliation_event_check"
  end

  create_table "communication_moderation_events", force: :cascade do |t|
    t.bigint "actor_id"
    t.bigint "subject_user_id"
    t.bigint "group_id"
    t.bigint "message_id"
    t.bigint "message_report_id"
    t.bigint "review_conversation_id"
    t.string "action", null: false
    t.string "reason", limit: 500, null: false
    t.jsonb "changeset", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.datetime "closed_at"
    t.datetime "anonymized_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_communication_moderation_events_on_actor_id"
    t.index ["closed_at", "anonymized_at"], name: "communication_moderation_events_retention"
    t.index ["group_id"], name: "index_communication_moderation_events_on_group_id"
    t.index ["message_id"], name: "index_communication_moderation_events_on_message_id"
    t.index ["message_report_id"], name: "index_communication_moderation_events_on_message_report_id"
    t.index ["review_conversation_id"], name: "communication_moderation_events_review", unique: true, where: "(review_conversation_id IS NOT NULL)"
    t.index ["review_conversation_id"], name: "idx_on_review_conversation_id_cb50974866"
    t.index ["subject_user_id"], name: "index_communication_moderation_events_on_subject_user_id"
    t.check_constraint "action::text = ANY (ARRAY['hide_message'::character varying::text, 'suspend_account'::character varying::text, 'reactivate_account'::character varying::text, 'suspend_group'::character varying::text, 'reactivate_group'::character varying::text, 'dismiss_report'::character varying::text, 'resolve_report'::character varying::text, 'uphold_review'::character varying::text, 'grant_review'::character varying::text])", name: "communication_moderation_events_action_check"
    t.check_constraint "anonymized_at IS NOT NULL AND actor_id IS NULL AND subject_user_id IS NULL AND group_id IS NULL AND message_id IS NULL AND message_report_id IS NULL OR anonymized_at IS NULL AND actor_id IS NOT NULL AND num_nonnulls(subject_user_id, group_id, message_id, message_report_id) = 1", name: "communication_moderation_events_target_check"
    t.check_constraint "length(TRIM(BOTH FROM reason)) > 0", name: "communication_moderation_events_reason_check"
  end

  create_table "communication_recipient_groups", force: :cascade do |t|
    t.bigint "communication_recipient_id", null: false
    t.bigint "group_id", null: false
    t.bigint "shop_id", null: false
    t.datetime "membership_joined_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["communication_recipient_id", "group_id"], name: "index_communication_recipient_groups_on_recipient_and_group", unique: true
    t.index ["communication_recipient_id"], name: "idx_on_communication_recipient_id_9a2da7f1b8"
    t.index ["group_id"], name: "index_communication_recipient_groups_on_group_id"
    t.index ["shop_id"], name: "index_communication_recipient_groups_on_shop_id"
  end

  create_table "communication_recipients", force: :cascade do |t|
    t.bigint "communication_id", null: false
    t.bigint "user_id", null: false
    t.bigint "shop_id"
    t.string "channel", null: false
    t.string "status", default: "pending", null: false
    t.string "suppression_reason", limit: 80
    t.integer "confirmed_revision", null: false
    t.integer "attempts", default: 0, null: false
    t.string "last_error_code", limit: 120
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "confirmed_preference_revision", default: 0, null: false
    t.index ["communication_id", "user_id", "channel"], name: "index_communication_recipients_on_communication_user_channel", unique: true
    t.index ["communication_id"], name: "index_communication_recipients_on_communication_id"
    t.index ["id", "shop_id"], name: "index_communication_recipients_on_id_and_shop_id", unique: true
    t.index ["shop_id"], name: "index_communication_recipients_on_shop_id"
    t.index ["status", "id"], name: "index_communication_recipients_for_dispatch"
    t.index ["user_id", "created_at", "id"], name: "idx_on_user_id_created_at_id_f21eeaa515"
    t.index ["user_id"], name: "index_communication_recipients_on_user_id"
    t.check_constraint "(channel::text = ANY (ARRAY['app'::character varying::text, 'email'::character varying::text])) AND (status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'suppressed'::character varying::text, 'unknown'::character varying::text])) AND confirmed_revision > 0 AND attempts >= 0 AND (status::text = 'sent'::text) = (delivered_at IS NOT NULL) AND (status::text = 'suppressed'::text) = (suppression_reason IS NOT NULL)", name: "communication_recipients_delivery_check"
    t.check_constraint "confirmed_preference_revision >= 0", name: "communication_recipients_preference_revision_check"
  end

  create_table "communication_targets", force: :cascade do |t|
    t.bigint "communication_id", null: false
    t.bigint "group_id"
    t.bigint "user_id"
    t.bigint "shop_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["communication_id", "group_id"], name: "index_communication_targets_on_communication_and_group", unique: true, where: "(group_id IS NOT NULL)"
    t.index ["communication_id", "user_id"], name: "index_communication_targets_on_communication_and_user", unique: true, where: "(user_id IS NOT NULL)"
    t.index ["communication_id"], name: "index_communication_targets_on_communication_id"
    t.index ["group_id"], name: "index_communication_targets_on_group_id"
    t.index ["shop_id"], name: "index_communication_targets_on_shop_id"
    t.index ["user_id"], name: "index_communication_targets_on_user_id"
    t.check_constraint "group_id IS NOT NULL AND user_id IS NULL AND shop_id IS NOT NULL OR group_id IS NULL AND user_id IS NOT NULL AND shop_id IS NULL", name: "communication_targets_one_target_check"
  end

  create_table "communications", force: :cascade do |t|
    t.string "scope_kind", null: false
    t.bigint "shop_id"
    t.bigint "author_id", null: false
    t.bigint "weekly_offer_id"
    t.string "category", null: false
    t.string "subject", null: false
    t.text "body", null: false
    t.string "status", default: "draft", null: false
    t.integer "revision", default: 1, null: false
    t.string "target_kind", null: false
    t.string "idempotency_key", null: false
    t.datetime "confirmed_at"
    t.integer "confirmed_revision"
    t.string "confirmed_recipients_digest", limit: 64
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "target_shop_id"
    t.index ["author_id", "idempotency_key"], name: "index_communications_on_author_and_idempotency_key", unique: true
    t.index ["author_id", "status", "created_at", "id"], name: "idx_on_author_id_status_created_at_id_986a4cad4c"
    t.index ["author_id"], name: "index_communications_on_author_id"
    t.index ["id", "shop_id"], name: "index_communications_on_id_and_shop_id", unique: true
    t.index ["shop_id", "created_at", "id"], name: "index_communications_on_shop_id_and_created_at_and_id"
    t.index ["shop_id"], name: "index_communications_on_shop_id"
    t.index ["target_shop_id"], name: "index_communications_on_target_shop_id"
    t.index ["weekly_offer_id"], name: "index_communications_on_weekly_offer_id"
    t.check_constraint "(status::text = ANY (ARRAY['draft'::character varying::text, 'confirmed'::character varying::text])) AND revision > 0 AND length(subject::text) >= 1 AND length(subject::text) <= 200 AND length(body) >= 1 AND length(body) <= 10000 AND length(idempotency_key::text) >= 1 AND length(idempotency_key::text) <= 128 AND (status::text = 'draft'::text AND confirmed_at IS NULL AND confirmed_revision IS NULL AND confirmed_recipients_digest IS NULL OR status::text = 'confirmed'::text AND confirmed_at IS NOT NULL AND confirmed_revision = revision AND confirmed_recipients_digest::text ~ '^[0-9a-f]{64}$'::text)", name: "communications_content_status_check"
    t.check_constraint "(target_kind::text = 'platform_shop_accounts'::text) = (target_shop_id IS NOT NULL)", name: "communications_target_shop_check"
    t.check_constraint "category::text = ANY (ARRAY['group_announcements'::character varying::text, 'shop_news'::character varying::text, 'promotions'::character varying::text])", name: "communications_category_check"
    t.check_constraint "scope_kind::text = 'shop'::text AND (target_kind::text = ANY (ARRAY['groups'::character varying::text, 'shop_followers'::character varying::text])) OR scope_kind::text = 'platform'::text AND (target_kind::text = ANY (ARRAY['platform_users'::character varying::text, 'platform_shop_responsibles'::character varying::text, 'platform_sellers'::character varying::text, 'platform_customers'::character varying::text, 'platform_shop_accounts'::character varying::text, 'platform_all_users'::character varying::text]))", name: "communications_target_kind_check"
    t.check_constraint "scope_kind::text = 'shop'::text AND shop_id IS NOT NULL OR scope_kind::text = 'platform'::text AND shop_id IS NULL", name: "communications_scope_check"
    t.check_constraint "status::text <> 'confirmed'::text OR confirmed_revision IS NOT NULL AND confirmed_recipients_digest IS NOT NULL", name: "communications_confirmed_values_not_null"
    t.check_constraint "target_kind::text = 'groups'::text AND (category::text = ANY (ARRAY['group_announcements'::character varying::text, 'promotions'::character varying::text])) OR target_kind::text = 'shop_followers'::text AND (category::text = ANY (ARRAY['shop_news'::character varying::text, 'promotions'::character varying::text])) OR (target_kind::text = ANY (ARRAY['platform_users'::character varying::text, 'platform_shop_responsibles'::character varying::text, 'platform_sellers'::character varying::text, 'platform_customers'::character varying::text, 'platform_shop_accounts'::character varying::text, 'platform_all_users'::character varying::text])) AND (category::text = ANY (ARRAY['shop_news'::character varying::text, 'promotions'::character varying::text]))", name: "communications_target_category_check"
    t.check_constraint "weekly_offer_id IS NULL OR scope_kind::text = 'shop'::text AND target_kind::text = 'groups'::text AND category::text = 'promotions'::text", name: "communications_weekly_offer_promotion_check"
  end

  create_table "conversation_participants", force: :cascade do |t|
    t.bigint "conversation_id", null: false
    t.bigint "user_id", null: false
    t.datetime "joined_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "revoked_at"
    t.index ["conversation_id", "user_id"], name: "index_conversation_participants_on_conversation_id_and_user_id", unique: true
    t.index ["conversation_id"], name: "index_conversation_participants_on_conversation_id"
    t.index ["user_id", "conversation_id"], name: "conversation_participants_active_user", where: "(revoked_at IS NULL)"
    t.index ["user_id"], name: "index_conversation_participants_on_user_id"
  end

  create_table "conversations", force: :cascade do |t|
    t.string "scope_kind", null: false
    t.bigint "shop_id"
    t.bigint "group_id"
    t.bigint "order_id"
    t.bigint "created_by_id", null: false
    t.string "subject", null: false
    t.string "status", default: "open", null: false
    t.integer "revision", default: 0, null: false
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_conversations_on_created_by_id"
    t.index ["group_id"], name: "conversations_single_group_thread", unique: true, where: "(group_id IS NOT NULL)"
    t.index ["group_id"], name: "index_conversations_on_group_id"
    t.index ["order_id"], name: "index_conversations_on_order_id"
    t.index ["shop_id", "created_at", "id"], name: "index_conversations_on_shop_id_and_created_at_and_id"
    t.index ["shop_id"], name: "index_conversations_on_shop_id"
    t.check_constraint "(scope_kind::text = ANY (ARRAY['direct'::character varying::text, 'support'::character varying::text])) AND shop_id IS NULL AND group_id IS NULL AND order_id IS NULL OR scope_kind::text = 'shop'::text AND shop_id IS NOT NULL AND group_id IS NULL OR scope_kind::text = 'group'::text AND shop_id IS NOT NULL AND group_id IS NOT NULL AND order_id IS NULL", name: "conversations_scope_check"
    t.check_constraint "(status::text = ANY (ARRAY['open'::character varying::text, 'closed'::character varying::text])) AND (status::text = 'closed'::text) = (closed_at IS NOT NULL)", name: "conversations_status_check"
    t.check_constraint "length(subject::text) >= 1 AND length(subject::text) <= 200 AND revision >= 0", name: "conversations_subject_check"
  end

  create_table "delivery_note_buyer_attributions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "delivery_note_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_id", "delivery_note_id"], name: "index_delivery_note_buyer_unique", unique: true
    t.index ["shop_id"], name: "index_delivery_note_buyer_attributions_on_shop_id"
    t.index ["user_id"], name: "index_delivery_note_buyer_attributions_on_user_id"
  end

  create_table "delivery_notes", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "order_event_id", null: false
    t.bigint "professional_customer_id"
    t.datetime "delivered_at", null: false
    t.jsonb "snapshot", null: false
    t.datetime "anonymized_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id"], name: "index_delivery_notes_on_id_and_shop_id", unique: true
    t.index ["order_event_id"], name: "index_delivery_notes_on_order_event_id", unique: true
    t.index ["order_id"], name: "index_delivery_notes_on_order_id", unique: true
    t.index ["professional_customer_id"], name: "index_delivery_notes_on_professional_customer_id"
    t.index ["shop_id", "professional_customer_id", "delivered_at"], name: "index_delivery_notes_monthly_selection"
    t.index ["shop_id"], name: "index_delivery_notes_on_shop_id"
  end

  create_table "fulfillment_configuration_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.jsonb "changed_fields", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_id", "record_type", "record_id"], name: "index_fulfillment_configuration_events_record"
    t.index ["shop_id"], name: "index_fulfillment_configuration_events_on_shop_id"
  end

  create_table "fulfillment_points", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.string "mode", null: false
    t.string "name", null: false
    t.text "location", null: false
    t.boolean "active", default: true, null: false
    t.integer "fee_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "instructions", default: "", null: false
    t.string "fee_price_basis"
    t.index ["id", "shop_id"], name: "index_fulfillment_points_on_id_and_shop_id", unique: true
    t.index ["shop_id", "active"], name: "index_fulfillment_points_on_shop_id_and_active"
    t.index ["shop_id"], name: "index_fulfillment_points_on_shop_id"
    t.check_constraint "fee_cents >= 0", name: "fulfillment_points_fee_nonnegative"
    t.check_constraint "fee_price_basis IS NULL OR (fee_price_basis::text = ANY (ARRAY['ht'::character varying::text, 'ttc'::character varying::text]))", name: "fulfillment_points_fee_price_basis_check"
    t.check_constraint "mode::text = ANY (ARRAY['pickup'::character varying::text, 'delivery'::character varying::text])", name: "fulfillment_points_mode_check"
  end

  create_table "fulfillment_slots", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "fulfillment_point_id", null: false
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.datetime "closes_at", null: false
    t.integer "capacity", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "anonymized_occupancy_count", default: 0, null: false
    t.index ["fulfillment_point_id"], name: "index_fulfillment_slots_on_fulfillment_point_id"
    t.index ["id", "shop_id"], name: "index_fulfillment_slots_on_id_and_shop_id", unique: true
    t.index ["shop_id", "fulfillment_point_id", "active", "closes_at"], name: "index_fulfillment_slots_on_availability"
    t.index ["shop_id"], name: "index_fulfillment_slots_on_shop_id"
    t.check_constraint "anonymized_occupancy_count >= 0", name: "fulfillment_slots_anonymized_occupancy_nonnegative"
    t.check_constraint "capacity > 0", name: "fulfillment_slots_capacity_positive"
    t.check_constraint "starts_at < ends_at", name: "fulfillment_slots_times_check"
  end

  create_table "group_consents", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_id", null: false
    t.bigint "recorded_by_id", null: false
    t.string "representative_name", null: false
    t.string "representative_role", null: false
    t.string "designated_email", null: false
    t.string "designated_role", null: false
    t.datetime "confirmed_at", null: false
    t.string "confirmation_channel", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["group_id", "confirmed_at"], name: "index_group_consents_on_group_id_and_confirmed_at"
    t.index ["group_id", "shop_id"], name: "index_group_consents_on_group_id_and_shop_id"
    t.index ["id", "shop_id"], name: "index_group_consents_on_id_and_shop_id", unique: true
    t.index ["shop_id"], name: "index_group_consents_on_shop_id"
  end

  create_table "group_deliveries", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_id", null: false
    t.bigint "weekly_offer_id", null: false
    t.bigint "current_version_id"
    t.string "status", default: "draft", null: false
    t.integer "cohort_revision", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["current_version_id"], name: "index_group_deliveries_on_current_version_id"
    t.index ["id", "shop_id", "group_id", "weekly_offer_id"], name: "group_deliveries_context_identity", unique: true
    t.index ["id", "shop_id"], name: "index_group_deliveries_on_id_and_shop_id", unique: true
    t.index ["shop_id", "group_id", "status"], name: "index_group_deliveries_on_shop_id_and_group_id_and_status"
    t.index ["weekly_offer_id", "group_id", "shop_id"], name: "idx_on_weekly_offer_id_group_id_shop_id_e467e3fb06"
    t.check_constraint "cohort_revision >= 0", name: "group_deliveries_cohort_revision"
    t.check_constraint "status::text = 'draft'::text OR current_version_id IS NOT NULL", name: "group_deliveries_confirmed_version"
    t.check_constraint "status::text = ANY (ARRAY['draft'::character varying::text, 'confirmed'::character varying::text, 'closed'::character varying::text])", name: "group_deliveries_status"
  end

  create_table "group_delivery_proposals", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_delivery_id", null: false
    t.bigint "source_version_id", null: false
    t.bigint "target_slot_id", null: false
    t.bigint "proposed_by_id"
    t.bigint "place_choice_event_id"
    t.integer "source_cohort_revision", null: false
    t.jsonb "proposed_fulfillment", null: false
    t.datetime "final_fulfillment_at", null: false
    t.text "reason"
    t.string "status", default: "pending", null: false
    t.datetime "resolved_at"
    t.string "idempotency_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["group_delivery_id", "idempotency_key"], name: "group_delivery_proposals_operation", unique: true
    t.index ["group_delivery_id"], name: "group_delivery_one_pending_proposal", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["id", "shop_id", "group_delivery_id"], name: "group_delivery_proposals_identity", unique: true
    t.index ["place_choice_event_id"], name: "index_group_delivery_proposals_on_place_choice_event_id"
    t.index ["proposed_by_id"], name: "index_group_delivery_proposals_on_proposed_by_id"
    t.index ["shop_id"], name: "index_group_delivery_proposals_on_shop_id"
    t.index ["source_version_id"], name: "index_group_delivery_proposals_on_source_version_id"
    t.index ["target_slot_id"], name: "index_group_delivery_proposals_on_target_slot_id"
    t.check_constraint "(status::text = 'pending'::text) = (resolved_at IS NULL)", name: "group_delivery_proposals_resolution"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'applied'::character varying::text, 'denied'::character varying::text, 'withdrawn'::character varying::text, 'voided'::character varying::text])", name: "group_delivery_proposals_status"
  end

  create_table "group_delivery_responses", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_delivery_id", null: false
    t.bigint "group_delivery_proposal_id", null: false
    t.bigint "order_id"
    t.bigint "buyer_id"
    t.integer "source_fulfillment_revision", null: false
    t.string "decision", default: "pending", null: false
    t.datetime "responded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["buyer_id"], name: "index_group_delivery_responses_on_buyer_id"
    t.index ["group_delivery_id"], name: "index_group_delivery_responses_on_group_delivery_id"
    t.index ["group_delivery_proposal_id", "order_id"], name: "group_delivery_responses_one_order", unique: true
    t.index ["order_id"], name: "index_group_delivery_responses_on_order_id"
    t.index ["shop_id"], name: "index_group_delivery_responses_on_shop_id"
    t.check_constraint "(decision::text = 'pending'::text) = (responded_at IS NULL)", name: "group_delivery_responses_date"
    t.check_constraint "decision::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'denied'::character varying::text])", name: "group_delivery_responses_decision"
  end

  create_table "group_delivery_versions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_delivery_id", null: false
    t.bigint "fulfillment_slot_id", null: false
    t.bigint "confirmed_by_id"
    t.bigint "group_delivery_proposal_id"
    t.integer "number", null: false
    t.datetime "final_fulfillment_at", null: false
    t.jsonb "fulfillment", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["confirmed_by_id"], name: "index_group_delivery_versions_on_confirmed_by_id"
    t.index ["fulfillment_slot_id"], name: "index_group_delivery_versions_on_fulfillment_slot_id"
    t.index ["group_delivery_id", "number"], name: "index_group_delivery_versions_on_group_delivery_id_and_number", unique: true
    t.index ["group_delivery_proposal_id"], name: "group_delivery_versions_one_application", unique: true
    t.index ["id", "shop_id", "group_delivery_id"], name: "group_delivery_versions_identity", unique: true
    t.index ["shop_id"], name: "index_group_delivery_versions_on_shop_id"
    t.check_constraint "number > 0", name: "group_delivery_versions_number"
  end

  create_table "group_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_id", null: false
    t.bigint "actor_id"
    t.string "event_type", null: false
    t.jsonb "event_data", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_group_events_on_actor_id"
    t.index ["group_id", "occurred_at", "id"], name: "index_group_events_on_group_id_and_occurred_at_and_id"
    t.index ["group_id", "shop_id"], name: "index_group_events_on_group_id_and_shop_id"
    t.index ["id", "shop_id"], name: "index_group_events_on_id_and_shop_id", unique: true
    t.index ["shop_id"], name: "index_group_events_on_shop_id"
  end

  create_table "group_invitations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_id", null: false
    t.bigint "invited_by_id", null: false
    t.bigint "group_consent_id"
    t.string "recipient_email", null: false
    t.string "role", null: false
    t.string "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "accepted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["group_consent_id"], name: "index_group_invitations_on_group_consent_id"
    t.index ["group_id", "recipient_email", "created_at"], name: "idx_on_group_id_recipient_email_created_at_5b8411b3dc"
    t.index ["group_id", "recipient_email", "role", "expires_at"], name: "index_group_invitations_on_group_recipient_role_expiry"
    t.index ["group_id", "shop_id"], name: "index_group_invitations_on_group_id_and_shop_id"
    t.index ["id", "shop_id"], name: "index_group_invitations_on_id_and_shop_id", unique: true
    t.index ["invited_by_id", "role", "created_at"], name: "index_group_invitations_on_sender_role_time"
    t.index ["invited_by_id"], name: "index_group_invitations_on_invited_by_id"
    t.index ["shop_id", "created_at"], name: "index_group_invitations_on_shop_id_and_created_at"
    t.index ["token_digest"], name: "index_group_invitations_on_token_digest", unique: true
    t.check_constraint "NOT (accepted_at IS NOT NULL AND revoked_at IS NOT NULL)", name: "group_invitations_terminal_state_check"
    t.check_constraint "expires_at > created_at", name: "group_invitations_expiration_check"
    t.check_constraint "role::text = ANY (ARRAY['member'::character varying::text, 'primary'::character varying::text, 'deputy'::character varying::text])", name: "group_invitations_role_check"
  end

  create_table "group_memberships", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_id", null: false
    t.bigint "user_id", null: false
    t.string "role", null: false
    t.string "status", default: "active", null: false
    t.datetime "joined_at", null: false
    t.datetime "left_at"
    t.string "departure_reason"
    t.datetime "suspended_at"
    t.string "suspension_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["group_id", "user_id"], name: "index_group_memberships_on_group_id_and_user_id", unique: true
    t.index ["group_id"], name: "index_group_memberships_on_single_active_deputy", unique: true, where: "(((role)::text = 'deputy'::text) AND ((status)::text = 'active'::text))"
    t.index ["group_id"], name: "index_group_memberships_on_single_primary", unique: true, where: "((role)::text = 'primary'::text)"
    t.index ["id", "shop_id"], name: "index_group_memberships_on_id_and_shop_id", unique: true
    t.index ["shop_id", "user_id", "status"], name: "index_group_memberships_on_shop_id_and_user_id_and_status"
    t.check_constraint "(status::text = 'suspended'::text) = (suspended_at IS NOT NULL)", name: "group_memberships_suspension_check"
    t.check_constraint "(status::text = ANY (ARRAY['left'::character varying::text, 'removed'::character varying::text])) = (left_at IS NOT NULL)", name: "group_memberships_departure_check"
    t.check_constraint "role::text = ANY (ARRAY['member'::character varying::text, 'primary'::character varying::text, 'deputy'::character varying::text])", name: "group_memberships_role_check"
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying::text, 'suspended'::character varying::text, 'left'::character varying::text, 'removed'::character varying::text])", name: "group_memberships_status_check"
  end

  create_table "group_notifications", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "group_id", null: false
    t.bigint "group_event_id", null: false
    t.bigint "recipient_id", null: false
    t.string "kind", null: false
    t.datetime "email_delivered_at"
    t.datetime "email_suppressed_at"
    t.datetime "next_email_attempt_at"
    t.integer "email_attempts", default: 0, null: false
    t.string "last_email_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "email_status", default: "pending", null: false
    t.datetime "email_attempted_at"
    t.index ["email_delivered_at", "email_suppressed_at", "next_email_attempt_at"], name: "index_group_notifications_pending_email"
    t.index ["email_status", "id"], name: "index_group_notifications_on_email_status_and_id"
    t.index ["group_event_id", "recipient_id", "kind"], name: "index_group_notifications_on_event_recipient_kind", unique: true
    t.index ["group_id", "shop_id"], name: "index_group_notifications_on_group_id_and_shop_id"
    t.index ["id", "shop_id"], name: "index_group_notifications_on_id_and_shop_id", unique: true
    t.index ["recipient_id"], name: "index_group_notifications_on_recipient_id"
    t.index ["shop_id"], name: "index_group_notifications_on_shop_id"
    t.check_constraint "email_attempts >= 0", name: "group_notifications_attempts_check"
    t.check_constraint "email_status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'suppressed'::character varying::text, 'unknown'::character varying::text])", name: "group_notifications_email_status_check"
  end

  create_table "group_requests", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "requested_by_id", null: false
    t.string "representative_name", null: false
    t.string "representative_role", null: false
    t.string "group_name", null: false
    t.string "status", default: "pending", null: false
    t.bigint "decided_by_id"
    t.datetime "decided_at"
    t.string "decision_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "group_id"
    t.index ["decided_by_id"], name: "index_group_requests_on_decided_by_id"
    t.index ["group_id", "shop_id"], name: "index_group_requests_on_group_id_and_shop_id"
    t.index ["id", "shop_id"], name: "index_group_requests_on_id_and_shop_id", unique: true
    t.index ["requested_by_id"], name: "index_group_requests_on_requested_by_id"
    t.index ["shop_id", "status", "created_at"], name: "index_group_requests_on_shop_id_and_status_and_created_at"
    t.check_constraint "(status::text = 'pending'::text) = (decided_at IS NULL AND decided_by_id IS NULL)", name: "group_requests_decision_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'refused'::character varying::text])", name: "group_requests_status_check"
  end

  create_table "groups", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "fulfillment_point_id"
    t.string "name", null: false
    t.string "status", default: "forming", null: false
    t.integer "revision", default: 0, null: false
    t.datetime "suspended_at"
    t.string "suspension_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "moderation_previous_status"
    t.index ["fulfillment_point_id", "shop_id"], name: "index_groups_on_fulfillment_point_id_and_shop_id"
    t.index ["id", "shop_id"], name: "index_groups_on_id_and_shop_id", unique: true
    t.index ["shop_id", "status", "id"], name: "index_groups_on_shop_id_and_status_and_id"
    t.check_constraint "(status::text = 'suspended'::text) = (suspended_at IS NOT NULL)", name: "groups_suspension_check"
    t.check_constraint "moderation_previous_status IS NULL OR (moderation_previous_status::text = ANY (ARRAY['forming'::character varying::text, 'active'::character varying::text]))", name: "groups_moderation_previous_status_check"
    t.check_constraint "revision >= 0", name: "groups_revision_check"
    t.check_constraint "status::text = ANY (ARRAY['forming'::character varying::text, 'active'::character varying::text, 'suspended'::character varying::text, 'closed'::character varying::text])", name: "groups_status_check"
  end

  create_table "invoice_draft_deliveries", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "invoice_draft_id", null: false
    t.bigint "delivery_note_id", null: false
    t.datetime "released_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["delivery_note_id"], name: "index_one_active_invoice_selection_per_note", unique: true, where: "(released_at IS NULL)"
    t.index ["invoice_draft_id", "delivery_note_id"], name: "index_invoice_selection_identity", unique: true
    t.index ["invoice_draft_id"], name: "index_invoice_draft_deliveries_on_invoice_draft_id"
    t.index ["shop_id"], name: "index_invoice_draft_deliveries_on_shop_id"
  end

  create_table "invoice_draft_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "invoice_draft_id", null: false
    t.bigint "invoice_draft_version_id"
    t.bigint "actor_id"
    t.string "action", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_invoice_draft_events_on_actor_id"
    t.index ["invoice_draft_id", "id"], name: "index_invoice_draft_events_on_invoice_draft_id_and_id"
    t.index ["invoice_draft_version_id"], name: "index_invoice_draft_events_on_invoice_draft_version_id"
    t.index ["shop_id"], name: "index_invoice_draft_events_on_shop_id"
    t.check_constraint "action::text = 'generate'::text AND invoice_draft_version_id IS NOT NULL OR (action::text = ANY (ARRAY['prepare'::character varying::text, 'abandon'::character varying::text])) AND invoice_draft_version_id IS NULL", name: "invoice_draft_events_action_check"
  end

  create_table "invoice_draft_versions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "invoice_draft_id", null: false
    t.integer "number", null: false
    t.string "generation_key", null: false
    t.jsonb "snapshot", null: false
    t.datetime "redacted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id", "invoice_draft_id"], name: "index_invoice_versions_identity", unique: true
    t.index ["invoice_draft_id", "generation_key"], name: "index_invoice_versions_generation_key", unique: true
    t.index ["invoice_draft_id", "number"], name: "index_invoice_draft_versions_on_invoice_draft_id_and_number", unique: true
    t.index ["shop_id"], name: "index_invoice_draft_versions_on_shop_id"
    t.check_constraint "number > 0 AND jsonb_typeof(snapshot) = 'object'::text", name: "invoice_versions_content_check"
  end

  create_table "invoice_drafts", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "professional_customer_id"
    t.date "month", null: false
    t.string "status", default: "preparing", null: false
    t.integer "version_count", default: 0, null: false
    t.datetime "abandoned_at"
    t.string "preparation_key", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "selection_mode", default: "selected", null: false
    t.index ["id", "shop_id"], name: "index_invoice_drafts_on_id_and_shop_id", unique: true
    t.index ["professional_customer_id"], name: "index_invoice_drafts_on_professional_customer_id"
    t.index ["shop_id", "month"], name: "index_invoice_drafts_on_shop_id_and_month"
    t.index ["shop_id", "preparation_key"], name: "index_invoice_drafts_on_shop_id_and_preparation_key", unique: true
    t.index ["shop_id"], name: "index_invoice_drafts_on_shop_id"
    t.check_constraint "EXTRACT(day FROM month) = 1::numeric", name: "invoice_drafts_month_check"
    t.check_constraint "selection_mode::text = ANY (ARRAY['selected'::character varying::text, 'month'::character varying::text])", name: "invoice_drafts_selection_mode_check"
    t.check_constraint "status::text = 'preparing'::text AND version_count = 0 AND abandoned_at IS NULL OR status::text = 'generated'::text AND version_count > 0 AND abandoned_at IS NULL OR status::text = 'abandoned'::text AND abandoned_at IS NOT NULL AND version_count >= 0", name: "invoice_drafts_state_check"
  end

  create_table "message_attachments", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "blob_id"
    t.integer "position", null: false
    t.string "scan_status", default: "pending", null: false
    t.datetime "scanned_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["blob_id"], name: "index_message_attachments_on_blob_id", unique: true
    t.index ["message_id", "position"], name: "index_message_attachments_on_message_id_and_position", unique: true
    t.index ["message_id"], name: "index_message_attachments_on_message_id"
    t.check_constraint "(scan_status::text = 'pending'::text) = (scanned_at IS NULL)", name: "message_attachments_scan_timestamp_check"
    t.check_constraint "(scan_status::text = 'rejected'::text) = (blob_id IS NULL)", name: "message_attachments_blob_status_check"
    t.check_constraint "\"position\" >= 1 AND \"position\" <= 3", name: "message_attachments_position_check"
    t.check_constraint "scan_status::text = ANY (ARRAY['pending'::character varying::text, 'clean'::character varying::text, 'rejected'::character varying::text])", name: "message_attachments_scan_status_check"
  end

  create_table "message_notifications", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "recipient_id", null: false
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "email_delivered_at"
    t.datetime "next_attempt_at"
    t.string "last_error_code"
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "kind", default: "message", null: false
    t.string "app_status", default: "pending", null: false
    t.datetime "app_decided_at"
    t.index ["app_status", "id"], name: "message_notifications_pending_app", where: "((app_status)::text = 'pending'::text)"
    t.index ["message_id", "recipient_id"], name: "index_message_notifications_on_message_id_and_recipient_id", unique: true
    t.index ["message_id"], name: "index_message_notifications_on_message_id"
    t.index ["recipient_id"], name: "index_message_notifications_on_recipient_id"
    t.index ["status", "next_attempt_at", "id"], name: "idx_on_status_next_attempt_at_id_19d01d472c"
    t.check_constraint "(app_status::text = ANY (ARRAY['pending'::character varying::text, 'delivered'::character varying::text, 'suppressed'::character varying::text])) AND (app_status::text = 'pending'::text) = (app_decided_at IS NULL)", name: "message_notifications_app_decision"
    t.check_constraint "(status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'suppressed'::character varying::text, 'unknown'::character varying::text])) AND attempts >= 0", name: "message_notifications_status_check"
    t.check_constraint "kind::text = ANY (ARRAY['message'::character varying::text, 'attachment_failure'::character varying::text])", name: "message_notifications_kind_check"
  end

  create_table "message_reports", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.bigint "reported_by_id", null: false
    t.string "reason", limit: 500, null: false
    t.string "status", default: "open", null: false
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["message_id", "reported_by_id"], name: "message_reports_one_open_per_reporter", unique: true, where: "((status)::text = 'open'::text)"
    t.index ["message_id"], name: "index_message_reports_on_message_id"
    t.index ["reported_by_id"], name: "index_message_reports_on_reported_by_id"
    t.index ["status", "created_at"], name: "index_message_reports_on_status_and_created_at"
    t.check_constraint "(status::text = 'open'::text) = (closed_at IS NULL)", name: "message_reports_closed_check"
    t.check_constraint "length(TRIM(BOTH FROM reason)) > 0", name: "message_reports_reason_check"
    t.check_constraint "status::text = ANY (ARRAY['open'::character varying::text, 'dismissed'::character varying::text, 'actioned'::character varying::text])", name: "message_reports_status_check"
  end

  create_table "messages", force: :cascade do |t|
    t.bigint "conversation_id", null: false
    t.bigint "author_id", null: false
    t.bigint "order_id"
    t.text "body", null: false
    t.string "status", default: "published", null: false
    t.string "idempotency_key", null: false
    t.datetime "published_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "weekly_offer_id"
    t.string "shop_sender_first_name", limit: 80
    t.index ["author_id", "created_at"], name: "index_messages_on_author_id_and_created_at"
    t.index ["author_id"], name: "index_messages_on_author_id"
    t.index ["conversation_id", "author_id", "idempotency_key"], name: "messages_idempotency", unique: true
    t.index ["conversation_id", "published_at", "id"], name: "index_messages_on_conversation_id_and_published_at_and_id"
    t.index ["conversation_id", "weekly_offer_id"], name: "index_messages_on_conversation_and_weekly_offer", unique: true, where: "(weekly_offer_id IS NOT NULL)"
    t.index ["conversation_id"], name: "index_messages_on_conversation_id"
    t.index ["order_id"], name: "index_messages_on_order_id"
    t.index ["weekly_offer_id"], name: "index_messages_on_weekly_offer_id"
    t.check_constraint "length(body) >= 1 AND length(body) <= 10000", name: "messages_body_check"
    t.check_constraint "length(idempotency_key::text) >= 1 AND length(idempotency_key::text) <= 128", name: "messages_key_check"
    t.check_constraint "status::text = 'hidden'::text OR (status::text = 'published'::text) = (published_at IS NOT NULL)", name: "messages_publication_check"
    t.check_constraint "status::text = ANY (ARRAY['pending_scan'::character varying::text, 'attachment_failed'::character varying::text, 'awaiting_text_confirmation'::character varying::text, 'published'::character varying::text, 'hidden'::character varying::text])", name: "messages_status_check"
  end

  create_table "mfa_recovery_codes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "code_digest", null: false
    t.datetime "used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code_digest"], name: "index_mfa_recovery_codes_on_code_digest", unique: true
    t.index ["user_id", "used_at"], name: "index_mfa_recovery_codes_on_user_id_and_used_at"
    t.index ["user_id"], name: "index_mfa_recovery_codes_on_user_id"
  end

  create_table "moderation_notices", force: :cascade do |t|
    t.bigint "communication_moderation_event_id", null: false
    t.bigint "recipient_id", null: false
    t.string "status", default: "pending", null: false
    t.integer "attempts", default: 0, null: false
    t.datetime "attempted_at"
    t.datetime "sent_at"
    t.string "last_error_code"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["communication_moderation_event_id", "recipient_id"], name: "moderation_notices_source_recipient", unique: true
    t.index ["communication_moderation_event_id"], name: "moderation_notices_event"
    t.index ["recipient_id"], name: "index_moderation_notices_on_recipient_id"
    t.index ["status", "id"], name: "index_moderation_notices_on_status_and_id"
    t.check_constraint "attempts >= 0", name: "moderation_notices_attempts_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'suppressed'::character varying::text, 'unknown'::character varying::text])", name: "moderation_notices_status_check"
  end

  create_table "moderation_review_requests", force: :cascade do |t|
    t.bigint "communication_moderation_event_id", null: false
    t.bigint "requested_by_id", null: false
    t.bigint "conversation_id", null: false
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["communication_moderation_event_id", "requested_by_id"], name: "moderation_reviews_event_requester", unique: true
    t.index ["communication_moderation_event_id"], name: "moderation_reviews_event"
    t.index ["conversation_id"], name: "index_moderation_review_requests_on_conversation_id"
    t.index ["conversation_id"], name: "moderation_reviews_conversation", unique: true
    t.index ["requested_by_id"], name: "index_moderation_review_requests_on_requested_by_id"
  end

  create_table "municipalities", force: :cascade do |t|
    t.string "code", null: false
    t.string "name", null: false
    t.jsonb "postal_codes", default: [], null: false
    t.decimal "latitude", precision: 10, scale: 6, null: false
    t.decimal "longitude", precision: 10, scale: 6, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((name)::text)", name: "index_municipalities_on_lower_name"
    t.index ["code"], name: "index_municipalities_on_code", unique: true
    t.check_constraint "latitude >= '-90'::integer::numeric AND latitude <= 90::numeric AND longitude >= '-180'::integer::numeric AND longitude <= 180::numeric", name: "municipalities_coordinates_check"
  end

  create_table "notification_email_reconciliation_events", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.bigint "shop_id"
    t.bigint "message_notification_id"
    t.bigint "moderation_notice_id"
    t.bigint "service_notification_event_id"
    t.string "source_kind", null: false
    t.bigint "source_id", null: false
    t.integer "attempt", null: false
    t.string "action", null: false
    t.string "previous_status", null: false
    t.string "resulting_status", null: false
    t.string "reason", limit: 500, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "order_notification_id"
    t.bigint "group_notification_id"
    t.index ["actor_id"], name: "index_notification_email_reconciliation_events_on_actor_id"
    t.index ["group_notification_id"], name: "idx_on_group_notification_id_1f2a6d4ee0"
    t.index ["message_notification_id"], name: "idx_on_message_notification_id_eea063380e"
    t.index ["moderation_notice_id"], name: "idx_on_moderation_notice_id_3f14cae5b8"
    t.index ["order_notification_id"], name: "idx_on_order_notification_id_df447c9718"
    t.index ["service_notification_event_id"], name: "idx_on_service_notification_event_id_56e07ffebf"
    t.index ["shop_id"], name: "index_notification_email_reconciliation_events_on_shop_id"
    t.index ["source_kind", "source_id", "attempt"], name: "index_notification_email_reconciliations_on_attempt", unique: true
  end

  create_table "notification_preference_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "notification_preference_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "session_id", null: false
    t.boolean "previous_enabled"
    t.boolean "enabled", null: false
    t.integer "revision", null: false
    t.string "origin", null: false
    t.string "consent_text_version", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["notification_preference_id", "revision"], name: "index_notification_preference_events_on_preference_revision", unique: true
    t.index ["notification_preference_id"], name: "index_notification_preference_events_on_preference"
    t.index ["user_id", "occurred_at", "id"], name: "index_notification_preference_events_on_user_and_time"
    t.index ["user_id"], name: "index_notification_preference_events_on_user_id"
    t.check_constraint "actor_id = user_id", name: "notification_preference_events_actor_check"
    t.check_constraint "origin::text = ANY (ARRAY['user'::character varying::text, 'legacy_email'::character varying::text])", name: "notification_preference_events_origin_check"
    t.check_constraint "revision > 0", name: "notification_preference_events_revision_check"
  end

  create_table "notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "category", null: false
    t.string "channel", null: false
    t.boolean "enabled", null: false
    t.integer "revision", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "user_id"], name: "index_notification_preferences_on_id_and_user_id", unique: true
    t.index ["user_id", "category", "channel"], name: "index_notification_preferences_on_user_category_channel", unique: true
    t.index ["user_id"], name: "index_notification_preferences_on_user_id"
    t.check_constraint "category::text = 'direct_messages'::text AND channel::text = 'email'::text OR (category::text = ANY (ARRAY['group_announcements'::character varying::text, 'shop_news'::character varying::text, 'promotions'::character varying::text])) AND (channel::text = ANY (ARRAY['app'::character varying::text, 'email'::character varying::text])) OR category::text = 'urgent_delivery_sms'::text AND channel::text = 'sms'::text", name: "notification_preferences_category_channel_check"
    t.check_constraint "revision >= 0", name: "notification_preferences_revision_check"
  end

  create_table "order_cancellation_requests", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "requested_by_id"
    t.string "status", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at", "id"], name: "index_pending_cancellations_for_reminders", where: "((status)::text = 'pending'::text)"
    t.index ["id", "shop_id", "order_id"], name: "index_cancellation_requests_on_identity", unique: true
    t.index ["order_id"], name: "index_one_pending_cancellation_per_order", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["order_id"], name: "index_order_cancellation_requests_on_order_id"
    t.index ["requested_by_id"], name: "index_order_cancellation_requests_on_requested_by_id"
    t.index ["shop_id"], name: "index_order_cancellation_requests_on_shop_id"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'denied'::character varying::text, 'closed_by_refusal'::character varying::text])", name: "order_cancellation_requests_status_check"
  end

  create_table "order_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "actor_id"
    t.bigint "session_id"
    t.bigint "order_cancellation_request_id"
    t.string "actor_role", null: false
    t.string "action", null: false
    t.string "from_status"
    t.string "to_status", null: false
    t.string "reason_code"
    t.text "reason"
    t.string "idempotency_key"
    t.jsonb "operation", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "notification_recorded_at"
    t.bigint "order_price_proposal_id"
    t.bigint "order_fulfillment_proposal_id"
    t.index ["actor_id"], name: "index_order_events_on_actor_id"
    t.index ["created_at", "id"], name: "index_order_events_pending_notifications", where: "(notification_recorded_at IS NULL)"
    t.index ["id", "shop_id", "order_id"], name: "index_order_events_on_identity", unique: true
    t.index ["order_cancellation_request_id"], name: "index_order_events_on_order_cancellation_request_id"
    t.index ["order_fulfillment_proposal_id"], name: "index_order_events_on_order_fulfillment_proposal_id"
    t.index ["order_id", "idempotency_key"], name: "index_order_events_on_operation_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["order_id"], name: "index_order_events_on_order_id"
    t.index ["order_price_proposal_id"], name: "index_order_events_on_order_price_proposal_id"
    t.index ["shop_id"], name: "index_order_events_on_shop_id"
    t.check_constraint "actor_role::text = ANY (ARRAY['buyer'::character varying::text, 'seller'::character varying::text])", name: "order_events_actor_role_check"
  end

  create_table "order_fulfillment_proposals", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "source_slot_id"
    t.bigint "target_slot_id"
    t.integer "source_revision", null: false
    t.jsonb "original_fulfillment", null: false
    t.jsonb "proposed_fulfillment", null: false
    t.datetime "final_fulfillment_at", null: false
    t.text "reason"
    t.string "status", default: "pending", null: false
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id", "order_id"], name: "index_fulfillment_proposals_identity", unique: true
    t.index ["order_id"], name: "index_one_pending_fulfillment_proposal", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["shop_id", "order_id"], name: "index_order_fulfillment_proposals_on_shop_id_and_order_id"
    t.index ["shop_id"], name: "index_order_fulfillment_proposals_on_shop_id"
    t.index ["source_slot_id"], name: "index_order_fulfillment_proposals_on_source_slot_id"
    t.index ["target_slot_id"], name: "index_order_fulfillment_proposals_on_target_slot_id"
    t.check_constraint "status::text = 'pending'::text AND resolved_at IS NULL OR status::text <> 'pending'::text AND resolved_at IS NOT NULL", name: "fulfillment_proposals_resolution"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'denied'::character varying::text, 'withdrawn'::character varying::text, 'voided'::character varying::text])", name: "fulfillment_proposals_status"
  end

  create_table "order_items", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "product_id", null: false
    t.bigint "stock_reservation_id"
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.string "product_name", null: false
    t.string "unit_code", null: false
    t.decimal "minimum_quantity", precision: 12, scale: 3, null: false
    t.decimal "quantity_step", precision: 12, scale: 3, null: false
    t.integer "unit_price_cents", null: false
    t.bigint "line_total_cents", null: false
    t.jsonb "price_rule", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.decimal "tax_rate_percent", precision: 7, scale: 4
    t.string "tax_treatment"
    t.text "tax_legal_reference"
    t.string "price_basis"
    t.index ["id", "shop_id", "order_id"], name: "index_order_items_on_identity", unique: true
    t.index ["order_id", "product_id"], name: "index_order_items_on_order_id_and_product_id", unique: true
    t.index ["order_id"], name: "index_order_items_on_order_id"
    t.index ["product_id"], name: "index_order_items_on_product_id"
    t.index ["shop_id"], name: "index_order_items_on_shop_id"
    t.index ["stock_reservation_id"], name: "index_order_items_on_stock_reservation_id"
    t.index ["stock_reservation_id"], name: "index_order_items_on_unique_reservation", unique: true, where: "(stock_reservation_id IS NOT NULL)"
    t.check_constraint "price_basis IS NULL OR (price_basis::text = ANY (ARRAY['ht'::character varying::text, 'ttc'::character varying::text]))", name: "order_items_price_basis_check"
    t.check_constraint "quantity > 0::numeric AND minimum_quantity > 0::numeric AND quantity_step > 0::numeric AND unit_price_cents >= 0 AND line_total_cents >= 0", name: "order_items_values_check"
    t.check_constraint "tax_rate_percent IS NULL OR tax_rate_percent >= 0::numeric AND tax_rate_percent <= 100::numeric", name: "order_items_tax_rate_percent_check"
    t.check_constraint "tax_treatment IS NULL OR (tax_treatment::text = ANY (ARRAY['taxable'::character varying::text, 'exempt'::character varying::text]))", name: "order_items_tax_treatment_check"
    t.check_constraint "tax_treatment::text IS DISTINCT FROM 'exempt'::text OR tax_rate_percent IS NULL OR tax_rate_percent = 0::numeric", name: "order_items_exempt_tax_rate_check"
  end

  create_table "order_notifications", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "order_event_id", null: false
    t.bigint "recipient_id"
    t.string "kind", null: false
    t.datetime "email_delivered_at"
    t.datetime "email_suppressed_at"
    t.datetime "next_email_attempt_at"
    t.integer "email_attempts", default: 0, null: false
    t.string "last_email_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "email_status", default: "pending", null: false
    t.datetime "email_attempted_at"
    t.index ["email_status", "id"], name: "index_order_notifications_on_email_status_and_id"
    t.index ["next_email_attempt_at", "id"], name: "index_order_notifications_pending_email", where: "((email_delivered_at IS NULL) AND (email_suppressed_at IS NULL))"
    t.index ["order_event_id", "recipient_id", "kind"], name: "index_order_notifications_on_event_recipient_kind", unique: true
    t.index ["order_event_id"], name: "index_order_notifications_on_order_event_id"
    t.index ["order_id"], name: "index_order_notifications_on_order_id"
    t.index ["recipient_id", "created_at"], name: "index_order_notifications_on_recipient_id_and_created_at"
    t.index ["recipient_id"], name: "index_order_notifications_on_recipient_id"
    t.index ["shop_id"], name: "index_order_notifications_on_shop_id"
    t.check_constraint "email_attempts >= 0 AND NOT (email_delivered_at IS NOT NULL AND email_suppressed_at IS NOT NULL)", name: "order_notifications_delivery_check"
    t.check_constraint "email_status::text = ANY (ARRAY['pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'suppressed'::character varying::text, 'unknown'::character varying::text])", name: "order_notifications_email_status_check"
  end

  create_table "order_payment_records", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "order_event_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "session_id", null: false
    t.string "action", null: false
    t.string "from_payment_status", null: false
    t.string "to_payment_status", null: false
    t.text "reason"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_order_payment_records_on_actor_id"
    t.index ["occurred_at", "id"], name: "index_order_payment_records_on_occurred_at_and_id"
    t.index ["order_event_id"], name: "index_order_payment_records_on_order_event_id", unique: true
    t.index ["shop_id", "order_id"], name: "index_order_payment_records_on_shop_id_and_order_id"
    t.index ["shop_id"], name: "index_order_payment_records_on_shop_id"
    t.check_constraint "action::text = 'mark_paid'::text AND from_payment_status::text = 'pending'::text AND to_payment_status::text = 'paid'::text AND reason IS NULL OR action::text = 'correct_payment'::text AND from_payment_status::text = 'paid'::text AND to_payment_status::text = 'pending'::text AND reason IS NOT NULL AND length(btrim(reason)) > 0", name: "order_payment_records_transition_check"
  end

  create_table "order_price_proposals", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "order_id", null: false
    t.bigint "order_item_id", null: false
    t.string "status", default: "pending", null: false
    t.integer "old_unit_price_cents", null: false
    t.integer "new_unit_price_cents", null: false
    t.bigint "old_line_total_cents", null: false
    t.bigint "new_line_total_cents", null: false
    t.jsonb "old_price_rule", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "new_price_rule"
    t.index ["id", "shop_id", "order_id"], name: "index_order_price_proposals_on_identity", unique: true
    t.index ["order_id"], name: "index_one_pending_price_proposal_per_order", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["order_item_id"], name: "index_order_price_proposals_on_order_item_id"
    t.index ["shop_id", "order_id"], name: "index_order_price_proposals_on_shop_id_and_order_id"
    t.index ["shop_id"], name: "index_order_price_proposals_on_shop_id"
    t.check_constraint "old_unit_price_cents >= 0 AND new_unit_price_cents >= 0 AND old_line_total_cents >= 0 AND new_line_total_cents >= 0 AND old_unit_price_cents <> new_unit_price_cents", name: "order_price_proposals_values_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying::text, 'accepted'::character varying::text, 'denied'::character varying::text, 'voided'::character varying::text])", name: "order_price_proposals_status_check"
  end

  create_table "orders", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id"
    t.bigint "fulfillment_slot_id"
    t.string "submission_key"
    t.string "summary_digest"
    t.jsonb "summary", null: false
    t.string "status", default: "submitted", null: false
    t.string "payment_status", default: "pending", null: false
    t.bigint "subtotal_cents", null: false
    t.bigint "fee_cents", null: false
    t.bigint "total_cents", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "confirmed_fulfillment_at"
    t.jsonb "confirmed_fulfillment"
    t.boolean "fulfillment_confirmation_required", default: true, null: false
    t.datetime "anonymized_at"
    t.integer "fulfillment_revision", default: 0, null: false
    t.bigint "professional_customer_id"
    t.bigint "group_id"
    t.bigint "weekly_offer_id"
    t.bigint "group_delivery_id"
    t.bigint "group_delivery_version_id"
    t.string "fee_price_basis"
    t.index ["created_at", "id"], name: "index_submitted_orders_for_reminders", where: "((status)::text = 'submitted'::text)"
    t.index ["fulfillment_slot_id"], name: "index_orders_on_fulfillment_slot_id"
    t.index ["group_delivery_id"], name: "index_orders_on_group_delivery_id"
    t.index ["group_delivery_version_id"], name: "index_orders_on_group_delivery_version_id"
    t.index ["group_id"], name: "index_orders_on_group_id"
    t.index ["id", "shop_id", "group_delivery_id"], name: "orders_group_delivery_identity", unique: true
    t.index ["id", "shop_id"], name: "index_orders_on_id_and_shop_id", unique: true
    t.index ["professional_customer_id"], name: "index_orders_on_professional_customer_id"
    t.index ["shop_id", "created_at", "id"], name: "index_orders_on_shop_and_created_at"
    t.index ["shop_id", "fulfillment_slot_id", "status"], name: "index_orders_on_slot_status"
    t.index ["shop_id", "user_id", "submission_key"], name: "index_orders_on_submission", unique: true
    t.index ["shop_id"], name: "index_orders_on_shop_id"
    t.index ["status", "id"], name: "index_orders_for_retention", where: "((anonymized_at IS NULL) AND ((status)::text = ANY (ARRAY[('delivered'::character varying)::text, ('cancelled'::character varying)::text])))"
    t.index ["user_id"], name: "index_orders_on_user_id"
    t.index ["weekly_offer_id"], name: "index_orders_on_weekly_offer_id"
    t.check_constraint "(confirmed_fulfillment_at IS NULL) = (confirmed_fulfillment IS NULL) AND (confirmed_fulfillment IS NULL OR jsonb_typeof(confirmed_fulfillment) = 'object'::text) AND ((status::text <> ALL (ARRAY['submitted'::character varying::text, 'refused'::character varying::text])) OR confirmed_fulfillment_at IS NULL) AND (NOT fulfillment_confirmation_required OR (status::text <> ALL (ARRAY['accepted'::character varying::text, 'preparing'::character varying::text, 'ready'::character varying::text, 'in_delivery'::character varying::text, 'delivered'::character varying::text])) OR confirmed_fulfillment_at IS NOT NULL)", name: "orders_confirmed_fulfillment_check"
    t.check_constraint "(status::text = ANY (ARRAY['submitted'::character varying::text, 'accepted'::character varying::text, 'preparing'::character varying::text, 'ready'::character varying::text, 'in_delivery'::character varying::text, 'delivered'::character varying::text, 'refused'::character varying::text, 'cancelled'::character varying::text])) AND (payment_status::text = ANY (ARRAY['pending'::character varying::text, 'paid'::character varying::text]))", name: "orders_workflow_and_payment_states_check"
    t.check_constraint "anonymized_at IS NULL AND user_id IS NOT NULL AND fulfillment_slot_id IS NOT NULL AND submission_key IS NOT NULL AND summary_digest IS NOT NULL OR anonymized_at IS NOT NULL AND user_id IS NULL AND fulfillment_slot_id IS NULL AND submission_key IS NULL AND summary_digest IS NULL", name: "orders_anonymization_identity_check"
    t.check_constraint "fee_price_basis IS NULL OR (fee_price_basis::text = ANY (ARRAY['ht'::character varying::text, 'ttc'::character varying::text]))", name: "orders_fee_price_basis_check"
    t.check_constraint "fulfillment_revision >= 0", name: "orders_fulfillment_revision_nonnegative"
    t.check_constraint "group_id IS NULL AND weekly_offer_id IS NULL AND group_delivery_id IS NULL AND group_delivery_version_id IS NULL OR group_id IS NOT NULL AND weekly_offer_id IS NOT NULL AND group_delivery_id IS NOT NULL AND group_delivery_version_id IS NOT NULL", name: "orders_complete_group_context"
    t.check_constraint "subtotal_cents >= 0 AND fee_cents >= 0 AND total_cents = (subtotal_cents + fee_cents)", name: "orders_totals_check"
  end

  create_table "personal_notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "kind", null: false
    t.string "source_key", null: false
    t.bigint "order_notification_id"
    t.bigint "group_notification_id"
    t.bigint "message_notification_id"
    t.bigint "service_notification_event_id"
    t.bigint "security_event_id"
    t.bigint "moderation_event_id"
    t.datetime "read_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "communication_recipient_id"
    t.index ["communication_recipient_id"], name: "index_personal_notifications_on_communication_recipient_id"
    t.index ["group_notification_id"], name: "index_personal_notifications_on_group_notification_id"
    t.index ["message_notification_id"], name: "index_personal_notifications_on_message_notification_id"
    t.index ["moderation_event_id"], name: "index_personal_notifications_on_moderation_event_id"
    t.index ["order_notification_id"], name: "index_personal_notifications_on_order_notification_id"
    t.index ["security_event_id"], name: "index_personal_notifications_on_security_event_id"
    t.index ["service_notification_event_id"], name: "index_personal_notifications_on_service_notification_event_id"
    t.index ["user_id", "created_at", "id"], name: "personal_notifications_inbox"
    t.index ["user_id", "read_at"], name: "index_personal_notifications_on_user_id_and_read_at"
    t.index ["user_id", "source_key"], name: "index_personal_notifications_on_user_id_and_source_key", unique: true
    t.index ["user_id"], name: "index_personal_notifications_on_user_id"
    t.check_constraint "num_nonnulls(order_notification_id, group_notification_id, message_notification_id, service_notification_event_id, security_event_id, moderation_event_id, communication_recipient_id) = 1", name: "personal_notifications_one_source"
    t.check_constraint "order_notification_id IS NOT NULL AND source_key::text = ('order_notification:'::text || order_notification_id::text) AND (kind::text = ANY (ARRAY['order'::character varying, 'delivery'::character varying, 'billing'::character varying]::text[])) OR group_notification_id IS NOT NULL AND source_key::text = ('group_notification:'::text || group_notification_id::text) AND kind::text = 'group'::text OR message_notification_id IS NOT NULL AND source_key::text = ('message_notification:'::text || message_notification_id::text) AND (kind::text = ANY (ARRAY['message'::character varying, 'attachment_failure'::character varying]::text[])) OR service_notification_event_id IS NOT NULL AND source_key::text = ('service_notification_event:'::text || service_notification_event_id::text) AND (kind::text = ANY (ARRAY['account'::character varying, 'security'::character varying, 'stock'::character varying, 'billing'::character varying]::text[])) OR security_event_id IS NOT NULL AND source_key::text = ('security_event:'::text || security_event_id::text) AND kind::text = 'security'::text OR moderation_event_id IS NOT NULL AND source_key::text = ('moderation_event:'::text || moderation_event_id::text) AND kind::text = 'moderation_decision'::text OR communication_recipient_id IS NOT NULL AND source_key::text = ('communication_recipient:'::text || communication_recipient_id::text) AND kind::text = 'communication'::text", name: "personal_notifications_source_identity"
  end

  create_table "platform_admin_access_logs", force: :cascade do |t|
    t.bigint "actor_id", null: false
    t.string "subject_type", null: false
    t.string "subject_id", null: false
    t.string "reason", null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_platform_admin_access_logs_on_actor_id"
    t.index ["subject_type", "subject_id", "created_at"], name: "index_platform_admin_access_logs_on_subject"
  end

  create_table "platform_export_attempts", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "platform_export_authorization_id", null: false
    t.uuid "attempt_key", null: false
    t.string "status", null: false
    t.datetime "reserved_at", null: false
    t.datetime "finished_at"
    t.datetime "reviewed_at"
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.string "content_digest", limit: 64
    t.string "resolution_outcome"
    t.text "resolution_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["attempt_key"], name: "index_platform_export_attempts_on_attempt_key", unique: true
    t.index ["id", "platform_export_authorization_id", "shop_id"], name: "index_platform_export_attempts_identity", unique: true
    t.index ["platform_export_authorization_id", "shop_id"], name: "index_platform_export_attempts_one_per_authorization", unique: true
    t.index ["resolved_by_id"], name: "index_platform_export_attempts_on_resolved_by_id"
    t.index ["shop_id"], name: "index_platform_export_attempts_on_shop_id"
    t.check_constraint "content_digest IS NULL OR content_digest::text ~ '^[0-9a-f]{64}$'::text", name: "platform_export_attempts_content_digest_check"
    t.check_constraint "resolution_outcome IS NULL OR (resolution_outcome::text = ANY (ARRAY['not_restituted'::character varying, 'server_completed'::character varying, 'indeterminate'::character varying]::text[]))", name: "platform_export_attempts_resolution_outcome_check"
    t.check_constraint "status::text = 'reserved'::text AND finished_at IS NULL AND resolved_at IS NULL AND reviewed_at IS NULL AND resolution_outcome IS NULL AND resolution_reason IS NULL OR (status::text = ANY (ARRAY['completed'::character varying, 'failed'::character varying, 'uncertain'::character varying]::text[])) AND finished_at IS NOT NULL AND resolved_at IS NULL AND reviewed_at IS NULL AND resolution_outcome IS NULL AND resolution_reason IS NULL OR status::text = 'resolved'::text AND finished_at IS NOT NULL AND resolved_at IS NOT NULL AND reviewed_at IS NOT NULL AND resolution_outcome IS NOT NULL AND length(btrim(resolution_reason)) > 0", name: "platform_export_attempts_resolution_check"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying, 'completed'::character varying, 'failed'::character varying, 'uncertain'::character varying, 'resolved'::character varying]::text[])", name: "platform_export_attempts_status_check"
  end

  create_table "platform_export_authorization_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "platform_export_authorization_id", null: false
    t.bigint "platform_export_attempt_id"
    t.bigint "attempt_authorization_id"
    t.bigint "attempt_shop_id"
    t.bigint "actor_id"
    t.string "actor_type", null: false
    t.string "actor_reference", limit: 64
    t.string "actor_role"
    t.string "action", null: false
    t.datetime "occurred_at", null: false
    t.string "scope_digest", limit: 64, null: false
    t.integer "evidence_version", null: false
    t.jsonb "evidence", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_platform_export_authorization_events_on_actor_id"
    t.index ["platform_export_attempt_id", "attempt_authorization_id", "attempt_shop_id"], name: "index_platform_export_authorization_events_attempt"
    t.index ["platform_export_authorization_id", "occurred_at", "id"], name: "index_platform_export_authorization_events_timeline"
    t.index ["shop_id"], name: "index_platform_export_authorization_events_on_shop_id"
    t.check_constraint "action::text = ANY (ARRAY['submission'::character varying, 'decision'::character varying, 'expiration'::character varying, 'revocation'::character varying, 'reservation'::character varying, 'result'::character varying, 'review'::character varying, 'resolution'::character varying, 'closure'::character varying]::text[])", name: "platform_export_authorization_events_action_check"
    t.check_constraint "actor_type::text = 'user'::text AND actor_reference::text ~ '^[0-9a-f]{64}$'::text AND actor_role IS NOT NULL OR actor_type::text = 'system'::text AND actor_reference IS NULL AND actor_role IS NULL AND actor_id IS NULL", name: "platform_export_authorization_events_actor_check"
    t.check_constraint "actor_type::text = ANY (ARRAY['user'::character varying, 'system'::character varying]::text[])", name: "platform_export_authorization_events_actor_type_check"
    t.check_constraint "platform_export_attempt_id IS NULL AND attempt_authorization_id IS NULL AND attempt_shop_id IS NULL OR platform_export_attempt_id IS NOT NULL AND attempt_authorization_id = platform_export_authorization_id AND attempt_shop_id = shop_id", name: "platform_export_authorization_events_attempt_identity_check"
    t.check_constraint "scope_digest::text ~ '^[0-9a-f]{64}$'::text AND evidence_version > 0 AND jsonb_typeof(evidence) = 'object'::text", name: "platform_export_authorization_events_evidence_check"
  end

  create_table "platform_export_authorization_items", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "platform_export_authorization_id", null: false
    t.string "source_type", null: false
    t.bigint "source_shop_id"
    t.bigint "order_id"
    t.bigint "delivery_note_id"
    t.bigint "invoice_draft_id"
    t.bigint "invoice_draft_version_id"
    t.uuid "source_reference", null: false
    t.string "snapshot_digest", limit: 64, null: false
    t.datetime "source_unavailable_at"
    t.string "source_unavailable_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["delivery_note_id", "source_shop_id"], name: "index_platform_export_authorization_items_on_note_source"
    t.index ["delivery_note_id"], name: "index_platform_export_authorization_items_on_delivery_note_id"
    t.index ["invoice_draft_version_id", "source_shop_id", "invoice_draft_id"], name: "index_platform_export_authorization_items_on_version_source"
    t.index ["invoice_draft_version_id"], name: "idx_on_invoice_draft_version_id_6b09d78d0c"
    t.index ["order_id", "source_shop_id"], name: "index_platform_export_authorization_items_on_order_source"
    t.index ["order_id"], name: "index_platform_export_authorization_items_on_order_id"
    t.index ["platform_export_authorization_id", "source_reference"], name: "index_platform_export_authorization_items_identity", unique: true
    t.index ["platform_export_authorization_id"], name: "idx_on_platform_export_authorization_id_ca906a04e3"
    t.index ["shop_id"], name: "index_platform_export_authorization_items_on_shop_id"
    t.check_constraint "(invoice_draft_version_id IS NULL) = (invoice_draft_id IS NULL)", name: "platform_export_authorization_items_invoice_identity_check"
    t.check_constraint "num_nonnulls(order_id, delivery_note_id, invoice_draft_version_id) = 0 AND source_shop_id IS NULL OR source_type::text = 'order'::text AND order_id IS NOT NULL AND delivery_note_id IS NULL AND invoice_draft_version_id IS NULL AND source_shop_id = shop_id OR source_type::text = 'delivery_note'::text AND order_id IS NULL AND delivery_note_id IS NOT NULL AND invoice_draft_version_id IS NULL AND source_shop_id = shop_id OR source_type::text = 'invoice_draft_version'::text AND order_id IS NULL AND delivery_note_id IS NULL AND invoice_draft_version_id IS NOT NULL AND source_shop_id = shop_id", name: "platform_export_authorization_items_source_identity_check"
    t.check_constraint "snapshot_digest::text ~ '^[0-9a-f]{64}$'::text", name: "platform_export_authorization_items_snapshot_digest_check"
    t.check_constraint "source_type::text = ANY (ARRAY['order'::character varying, 'delivery_note'::character varying, 'invoice_draft_version'::character varying]::text[])", name: "platform_export_authorization_items_source_type_check"
    t.check_constraint "source_unavailable_at IS NULL AND source_unavailable_reason IS NULL OR source_unavailable_at IS NOT NULL AND length(btrim(source_unavailable_reason::text)) > 0", name: "platform_export_authorization_items_unavailable_check"
  end

  create_table "platform_export_authorizations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "requested_by_id"
    t.bigint "decided_by_id"
    t.bigint "revoked_by_id"
    t.bigint "previous_authorization_id"
    t.bigint "previous_shop_id"
    t.text "purpose", null: false
    t.text "recipient", null: false
    t.string "status", default: "pending", null: false
    t.integer "scope_version", null: false
    t.string "scope_digest", limit: 64, null: false
    t.datetime "submitted_at", null: false
    t.datetime "pending_expires_at", null: false
    t.datetime "decided_at"
    t.datetime "authorization_expires_at"
    t.datetime "revoked_at"
    t.datetime "consumed_at"
    t.datetime "closed_at"
    t.text "decision_reason"
    t.text "revocation_reason"
    t.text "closure_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["decided_by_id"], name: "index_platform_export_authorizations_on_decided_by_id"
    t.index ["id", "shop_id"], name: "index_platform_export_authorizations_on_id_and_shop", unique: true
    t.index ["previous_authorization_id", "previous_shop_id"], name: "index_platform_export_authorizations_on_previous"
    t.index ["requested_by_id"], name: "index_platform_export_authorizations_on_requested_by_id"
    t.index ["revoked_by_id"], name: "index_platform_export_authorizations_on_revoked_by_id"
    t.index ["shop_id", "closed_at"], name: "index_platform_export_authorizations_for_retention"
    t.index ["shop_id", "status", "authorization_expires_at"], name: "index_platform_export_authorizations_for_approved"
    t.index ["shop_id", "status", "pending_expires_at"], name: "index_platform_export_authorizations_for_pending"
    t.index ["shop_id"], name: "index_platform_export_authorizations_on_shop_id"
    t.check_constraint "authorization_expires_at IS NULL OR decided_at IS NOT NULL AND authorization_expires_at = (decided_at + 'PT24H'::interval)", name: "platform_export_authorizations_approved_expiry_check"
    t.check_constraint "length(btrim(purpose)) > 0 AND length(btrim(recipient)) > 0", name: "platform_export_authorizations_request_details_check"
    t.check_constraint "pending_expires_at = (submitted_at + 'PT168H'::interval)", name: "platform_export_authorizations_pending_expiry_check"
    t.check_constraint "previous_authorization_id IS NULL AND previous_shop_id IS NULL OR previous_authorization_id IS NOT NULL AND previous_shop_id = shop_id", name: "platform_export_authorizations_previous_identity_check"
    t.check_constraint "scope_version > 0 AND scope_digest::text ~ '^[0-9a-f]{64}$'::text", name: "platform_export_authorizations_scope_check"
    t.check_constraint "status::text = 'pending'::text AND decided_at IS NULL AND authorization_expires_at IS NULL AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NULL OR status::text = 'approved'::text AND decided_at IS NOT NULL AND authorization_expires_at = (decided_at + 'PT24H'::interval) AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NULL OR status::text = 'refused'::text AND decided_at IS NOT NULL AND authorization_expires_at IS NULL AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NOT NULL OR status::text = 'expired'::text AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NOT NULL OR status::text = 'revoked'::text AND decided_at IS NOT NULL AND authorization_expires_at = (decided_at + 'PT24H'::interval) AND revoked_at IS NOT NULL AND length(btrim(revocation_reason)) > 0 AND consumed_at IS NULL AND closed_at IS NOT NULL OR status::text = 'consumed'::text AND decided_at IS NOT NULL AND authorization_expires_at = (decided_at + 'PT24H'::interval) AND consumed_at IS NOT NULL AND revoked_at IS NULL", name: "platform_export_authorizations_state_check"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying, 'approved'::character varying, 'refused'::character varying, 'expired'::character varying, 'revoked'::character varying, 'consumed'::character varying]::text[])", name: "platform_export_authorizations_status_check"
  end

  create_table "private_export_cleanup_states", force: :cascade do |t|
    t.string "domain", null: false
    t.datetime "monitoring_started_at", null: false
    t.datetime "last_started_at"
    t.datetime "last_finished_at"
    t.datetime "last_success_at"
    t.bigint "cursor_id", default: 0, null: false
    t.integer "deleted_count", default: 0, null: false
    t.integer "failed_count", default: 0, null: false
    t.bigint "retry_runs", default: 0, null: false
    t.bigint "duration_ms", default: 0, null: false
    t.bigint "pending_count", default: 0, null: false
    t.datetime "oldest_due_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["domain"], name: "index_private_export_cleanup_states_on_domain", unique: true
    t.check_constraint "cursor_id >= 0 AND deleted_count >= 0 AND failed_count >= 0 AND retry_runs >= 0 AND duration_ms >= 0 AND pending_count >= 0", name: "private_export_cleanup_states_counts_check"
    t.check_constraint "domain::text = ANY (ARRAY['orders'::character varying::text, 'professional_customers'::character varying::text])", name: "private_export_cleanup_states_domain_check"
  end

  create_table "product_categories", force: :cascade do |t|
    t.string "name", limit: 200, null: false
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "lower((name)::text)", name: "index_product_categories_on_lower_name", unique: true
    t.index ["archived_at"], name: "index_product_categories_on_archived_at"
    t.check_constraint "name::text = btrim(name::text) AND char_length(name::text) >= 1 AND char_length(name::text) <= 200", name: "product_categories_name_check"
  end

  create_table "product_category_events", force: :cascade do |t|
    t.bigint "product_category_id", null: false
    t.bigint "actor_id", null: false
    t.string "action", null: false
    t.string "reason", limit: 500, null: false
    t.string "previous_name", limit: 200
    t.string "new_name", limit: 200
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_product_category_events_on_actor_id"
    t.index ["created_at", "id"], name: "index_category_events_on_time"
    t.index ["product_category_id", "created_at", "id"], name: "index_category_events_on_category_and_time"
    t.index ["product_category_id"], name: "index_product_category_events_on_product_category_id"
    t.check_constraint "action::text = 'created'::text AND previous_name IS NULL AND new_name IS NOT NULL AND char_length(btrim(new_name::text)) > 0 OR action::text = 'renamed'::text AND previous_name IS NOT NULL AND char_length(btrim(previous_name::text)) > 0 AND new_name IS NOT NULL AND char_length(btrim(new_name::text)) > 0 AND previous_name::text <> new_name::text OR action::text = 'archived'::text AND previous_name IS NOT NULL AND char_length(btrim(previous_name::text)) > 0 AND new_name IS NULL", name: "category_events_action_values"
    t.check_constraint "char_length(btrim(reason::text)) > 0", name: "category_events_reason_present"
  end

  create_table "product_code_corrections", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "actor_id", null: false
    t.string "previous_code", limit: 100, null: false, collation: "C"
    t.string "new_code", limit: 100, null: false, collation: "C"
    t.string "reason", limit: 500, null: false
    t.uuid "request_reference", null: false
    t.datetime "created_at", null: false
    t.index ["actor_id", "created_at"], name: "index_code_corrections_on_actor_time"
    t.index ["product_id", "created_at", "id"], name: "index_code_corrections_on_product_time"
    t.index ["request_reference"], name: "index_product_code_corrections_on_request_reference", unique: true
    t.index ["shop_id", "created_at", "id"], name: "index_code_corrections_on_shop_time"
    t.check_constraint "previous_code::text <> new_code::text", name: "product_code_corrections_distinct_codes"
    t.check_constraint "reason::text = btrim(reason::text, ' \t\n\r\f\v'::text) AND char_length(reason::text) >= 10 AND char_length(reason::text) <= 500", name: "product_code_corrections_reason_check"
  end

  create_table "product_code_reservations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.string "code", limit: 100, null: false, collation: "C"
    t.datetime "created_at", null: false
    t.index ["product_id"], name: "index_product_code_reservations_on_product_id"
    t.index ["shop_id", "code"], name: "index_code_reservations_on_shop_and_code", unique: true
    t.index ["shop_id", "product_id", "code"], name: "index_code_reservations_on_shop_product_code", unique: true
    t.check_constraint "code::text ~ '^[A-Za-z0-9]'::text AND code::text !~ '[^A-Za-z0-9._/-]'::text", name: "product_code_reservations_format_check"
  end

  create_table "product_favorites", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["product_id"], name: "index_product_favorites_on_product_id"
    t.index ["shop_id"], name: "index_product_favorites_on_shop_id"
    t.index ["user_id", "product_id"], name: "index_product_favorites_on_user_id_and_product_id", unique: true
    t.index ["user_id"], name: "index_product_favorites_on_user_id"
  end

  create_table "product_import_previews", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.bigint "session_id", null: false
    t.string "token_digest", null: false
    t.string "state", default: "pending", null: false
    t.text "payload"
    t.integer "visited_pages", default: 0, null: false
    t.integer "page_count", null: false
    t.datetime "expires_at", null: false
    t.datetime "receipt_expires_at"
    t.integer "created_count"
    t.integer "updated_count"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_product_import_previews_pending_expiration", where: "((state)::text = 'pending'::text)"
    t.index ["receipt_expires_at"], name: "index_product_import_previews_receipt_expiration", where: "((state)::text = 'confirmed'::text)"
    t.index ["session_id"], name: "index_product_import_previews_on_session_id"
    t.index ["shop_id"], name: "index_product_import_previews_on_shop_id"
    t.index ["token_digest"], name: "index_product_import_previews_on_token_digest", unique: true
    t.index ["user_id"], name: "index_product_import_previews_on_user_id"
    t.check_constraint "char_length(btrim(token_digest::text)) > 0", name: "product_import_previews_token_present"
    t.check_constraint "state::text = 'pending'::text AND payload IS NOT NULL AND receipt_expires_at IS NULL AND created_count IS NULL AND updated_count IS NULL OR state::text = 'confirmed'::text AND payload IS NULL AND receipt_expires_at IS NOT NULL AND created_count IS NOT NULL AND created_count >= 0 AND updated_count IS NOT NULL AND updated_count >= 0", name: "product_import_previews_state_consistent"
    t.check_constraint "visited_pages >= 0 AND page_count > 0", name: "product_import_previews_pages_valid"
  end

  create_table "product_inventories", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.decimal "on_hand_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "reserved_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "allocated_quantity", precision: 12, scale: 3, default: "0.0", null: false
    t.decimal "low_stock_threshold", precision: 12, scale: 3
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id", "product_id"], name: "index_product_inventories_on_id_shop_and_product", unique: true
    t.index ["id", "shop_id"], name: "index_product_inventories_on_id_and_shop_id", unique: true
    t.index ["product_id"], name: "index_product_inventories_on_product_id", unique: true
    t.index ["shop_id"], name: "index_product_inventories_on_shop_id"
    t.check_constraint "(reserved_quantity + allocated_quantity) <= on_hand_quantity", name: "product_inventories_commitments_within_stock"
    t.check_constraint "low_stock_threshold IS NULL OR low_stock_threshold >= 0::numeric", name: "product_inventories_threshold_nonnegative"
    t.check_constraint "on_hand_quantity >= 0::numeric AND reserved_quantity >= 0::numeric AND allocated_quantity >= 0::numeric", name: "product_inventories_quantities_nonnegative"
  end

  create_table "product_moderation_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "actor_id", null: false
    t.string "measure", null: false
    t.string "category", null: false
    t.text "reason", null: false
    t.text "corrections", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "closed_at"
    t.datetime "notification_delivered_at"
    t.index ["actor_id"], name: "index_product_moderation_events_on_actor_id"
    t.index ["closed_at"], name: "index_product_moderation_events_on_closed_at"
    t.index ["notification_delivered_at"], name: "index_moderation_events_pending_notifications", where: "(notification_delivered_at IS NULL)"
    t.index ["product_id", "created_at"], name: "index_product_moderation_events_on_product_id_and_created_at"
    t.index ["product_id"], name: "index_product_moderation_events_on_product_id"
    t.index ["shop_id"], name: "index_product_moderation_events_on_shop_id"
  end

  create_table "product_moderation_resolutions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "product_moderation_review_id"
    t.bigint "product_moderation_event_id", null: false
    t.bigint "actor_id", null: false
    t.string "category", null: false
    t.string "outcome", null: false
    t.text "reason", null: false
    t.text "corrections"
    t.datetime "decided_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_product_moderation_resolutions_on_actor_id"
    t.index ["decided_at"], name: "index_product_moderation_resolutions_on_decided_at"
    t.index ["product_id"], name: "index_product_moderation_resolutions_on_product_id"
    t.index ["product_moderation_event_id"], name: "idx_on_product_moderation_event_id_5f77a1ae54"
    t.index ["product_moderation_review_id"], name: "index_moderation_resolutions_on_review", unique: true
    t.index ["shop_id"], name: "index_product_moderation_resolutions_on_shop_id"
  end

  create_table "product_moderation_review_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_moderation_review_id", null: false
    t.bigint "actor_id"
    t.string "event_type", null: false
    t.text "message"
    t.string "outcome"
    t.date "deadline_on"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "notification_delivered_at"
    t.index ["actor_id"], name: "index_product_moderation_review_events_on_actor_id"
    t.index ["notification_delivered_at"], name: "index_review_events_pending_notifications", where: "((notification_delivered_at IS NULL) AND ((event_type)::text = ANY (ARRAY[('information_requested'::character varying)::text, ('decided'::character varying)::text])))"
    t.index ["product_moderation_review_id", "id"], name: "index_review_events_history"
    t.index ["product_moderation_review_id"], name: "index_review_events_on_review_id"
    t.index ["shop_id"], name: "index_product_moderation_review_events_on_shop_id"
  end

  create_table "product_moderation_reviews", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "product_moderation_event_id", null: false
    t.bigint "seller_id", null: false
    t.string "reference", null: false
    t.string "status", default: "received", null: false
    t.text "statement", null: false
    t.boolean "urgent", default: false, null: false
    t.date "acknowledgement_due_on", null: false
    t.datetime "acknowledged_at"
    t.date "decision_due_on", null: false
    t.datetime "information_requested_at"
    t.datetime "decided_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "closed_at"
    t.index ["closed_at"], name: "index_product_moderation_reviews_on_closed_at"
    t.index ["product_id"], name: "index_open_product_moderation_reviews_on_product", unique: true, where: "((status)::text <> ALL (ARRAY[('decided'::character varying)::text, ('superseded'::character varying)::text]))"
    t.index ["product_id"], name: "index_product_moderation_reviews_on_product_id"
    t.index ["product_moderation_event_id"], name: "idx_on_product_moderation_event_id_ce06ddea07"
    t.index ["reference"], name: "index_product_moderation_reviews_on_reference", unique: true
    t.index ["seller_id"], name: "index_product_moderation_reviews_on_seller_id"
    t.index ["shop_id", "status", "urgent", "decision_due_on"], name: "index_product_moderation_reviews_queue"
    t.index ["shop_id"], name: "index_product_moderation_reviews_on_shop_id"
    t.check_constraint "status::text = ANY (ARRAY['received'::character varying::text, 'waiting_for_information'::character varying::text, 'in_review'::character varying::text, 'decided'::character varying::text, 'superseded'::character varying::text])", name: "product_moderation_reviews_status_check"
  end

  create_table "product_price_rules", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "created_by_id", null: false
    t.string "customer_type"
    t.decimal "minimum_quantity", precision: 12, scale: 3
    t.integer "price_cents", null: false
    t.datetime "superseded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "price_basis"
    t.bigint "gross_unit_ht_cents"
    t.bigint "discount_unit_ht_cents"
    t.decimal "discount_percent", precision: 7, scale: 4
    t.index ["created_by_id"], name: "index_product_price_rules_on_created_by_id"
    t.index ["product_id", "customer_type", "minimum_quantity"], name: "index_active_combined_price_rule", unique: true, where: "((customer_type IS NOT NULL) AND (minimum_quantity IS NOT NULL) AND (superseded_at IS NULL))"
    t.index ["product_id", "customer_type"], name: "index_active_customer_price_rule", unique: true, where: "((customer_type IS NOT NULL) AND (minimum_quantity IS NULL) AND (superseded_at IS NULL))"
    t.index ["product_id", "minimum_quantity"], name: "index_active_quantity_price_rule", unique: true, where: "((customer_type IS NULL) AND (minimum_quantity IS NOT NULL) AND (superseded_at IS NULL))"
    t.index ["product_id"], name: "index_active_base_price_rule", unique: true, where: "((customer_type IS NULL) AND (minimum_quantity IS NULL) AND (superseded_at IS NULL))"
    t.index ["product_id"], name: "index_product_price_rules_on_product_id"
    t.index ["shop_id"], name: "index_product_price_rules_on_shop_id"
    t.check_constraint "customer_type IS NULL OR (customer_type::text = ANY (ARRAY['individual'::character varying::text, 'professional'::character varying::text, 'group'::character varying::text]))", name: "product_price_rules_customer_type_check"
    t.check_constraint "discount_percent IS NULL OR discount_percent >= 0::numeric AND discount_percent <= 100::numeric", name: "product_price_rules_discount_percent_check"
    t.check_constraint "discount_unit_ht_cents IS NULL AND discount_percent IS NULL OR gross_unit_ht_cents IS NOT NULL AND (discount_unit_ht_cents IS NULL OR discount_unit_ht_cents <= gross_unit_ht_cents)", name: "product_price_rules_discount_requires_gross_check"
    t.check_constraint "discount_unit_ht_cents IS NULL OR discount_percent IS NULL", name: "product_price_rules_single_discount_check"
    t.check_constraint "discount_unit_ht_cents IS NULL OR discount_unit_ht_cents >= 0 AND discount_unit_ht_cents <= 2147483647", name: "product_price_rules_discount_unit_ht_cents_check"
    t.check_constraint "gross_unit_ht_cents IS NULL OR gross_unit_ht_cents >= 0 AND gross_unit_ht_cents <= 2147483647", name: "product_price_rules_gross_unit_ht_cents_check"
    t.check_constraint "minimum_quantity IS NULL OR minimum_quantity > 0::numeric", name: "product_price_rules_minimum_quantity_check"
    t.check_constraint "price_basis IS NULL OR (price_basis::text = ANY (ARRAY['ht'::character varying::text, 'ttc'::character varying::text]))", name: "product_price_rules_price_basis_check"
    t.check_constraint "price_cents >= 0", name: "product_price_rules_price_nonnegative"
  end

  create_table "product_reports", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "reporter_id"
    t.string "category", null: false
    t.text "reason", null: false
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["closed_at", "created_at"], name: "index_product_reports_on_closed_at_and_created_at"
    t.index ["product_id"], name: "index_product_reports_on_product_id"
    t.index ["reporter_id"], name: "index_product_reports_on_reporter_id"
    t.index ["shop_id"], name: "index_product_reports_on_shop_id"
  end

  create_table "product_review_attachments", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_moderation_review_id", null: false
    t.string "scan_status", default: "pending", null: false
    t.string "scan_result"
    t.datetime "scanned_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "blob_id"
    t.index ["blob_id"], name: "index_product_review_attachments_on_blob_id", unique: true
    t.index ["product_moderation_review_id"], name: "index_review_attachments_on_review"
    t.index ["shop_id"], name: "index_product_review_attachments_on_shop_id"
    t.check_constraint "(scan_status::text = 'rejected'::text) = (blob_id IS NULL)", name: "review_attachments_blob_status_check"
    t.check_constraint "scan_status::text = ANY (ARRAY['pending'::character varying::text, 'clean'::character varying::text, 'rejected'::character varying::text])", name: "review_attachments_scan_status_check"
  end

  create_table "products", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.string "name", null: false
    t.text "description"
    t.string "category"
    t.string "origin"
    t.string "unit"
    t.boolean "available", default: true, null: false
    t.boolean "published", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "moderation_status", default: "none", null: false
    t.string "unit_code"
    t.decimal "minimum_quantity", precision: 12, scale: 3
    t.decimal "quantity_step", precision: 12, scale: 3
    t.bigint "product_category_id"
    t.string "code", limit: 100, collation: "C"
    t.decimal "tax_rate_percent", precision: 7, scale: 4
    t.string "tax_treatment"
    t.text "tax_legal_reference"
    t.index ["id", "shop_id"], name: "index_products_on_id_and_shop_id", unique: true
    t.index ["product_category_id"], name: "index_products_on_product_category_id"
    t.index ["shop_id", "code"], name: "index_products_on_shop_id_and_code", unique: true, where: "(code IS NOT NULL)"
    t.index ["shop_id", "published"], name: "index_products_on_shop_id_and_published"
    t.index ["shop_id"], name: "index_products_on_shop_id"
    t.check_constraint "(minimum_quantity IS NULL OR minimum_quantity > 0::numeric) AND (quantity_step IS NULL OR quantity_step > 0::numeric)", name: "products_quantity_rules_positive"
    t.check_constraint "code IS NULL OR code::text ~ '^[A-Za-z0-9]'::text AND code::text !~ '[^A-Za-z0-9._/-]'::text", name: "products_code_format_check"
    t.check_constraint "moderation_status::text = ANY (ARRAY['none'::character varying::text, 'correction_requested'::character varying::text, 'suspended'::character varying::text])", name: "products_moderation_status_check"
    t.check_constraint "tax_rate_percent IS NULL OR tax_rate_percent >= 0::numeric AND tax_rate_percent <= 100::numeric", name: "products_tax_rate_percent_check"
    t.check_constraint "tax_treatment IS NULL OR (tax_treatment::text = ANY (ARRAY['taxable'::character varying::text, 'exempt'::character varying::text]))", name: "products_tax_treatment_check"
    t.check_constraint "tax_treatment::text IS DISTINCT FROM 'exempt'::text OR tax_rate_percent IS NULL OR tax_rate_percent = 0::numeric", name: "products_exempt_tax_rate_check"
    t.check_constraint "unit_code IS NULL AND minimum_quantity IS NULL AND quantity_step IS NULL OR unit_code IS NOT NULL AND minimum_quantity > 0::numeric AND quantity_step > 0::numeric AND ((unit_code::text = ANY (ARRAY['piece'::character varying::text, 'bunch'::character varying::text, 'basket'::character varying::text, 'bottle'::character varying::text, 'jar'::character varying::text, 'bag'::character varying::text, 'box'::character varying::text, 'dozen'::character varying::text])) AND minimum_quantity = trunc(minimum_quantity) AND quantity_step = trunc(quantity_step) OR (unit_code::text = ANY (ARRAY['kg'::character varying::text, 'g'::character varying::text, 'L'::character varying::text, 'mL'::character varying::text])))", name: "products_quantity_configuration_consistency"
    t.check_constraint "unit_code IS NULL OR (unit_code::text = ANY (ARRAY['piece'::character varying::text, 'bunch'::character varying::text, 'basket'::character varying::text, 'bottle'::character varying::text, 'jar'::character varying::text, 'bag'::character varying::text, 'box'::character varying::text, 'dozen'::character varying::text, 'kg'::character varying::text, 'g'::character varying::text, 'L'::character varying::text, 'mL'::character varying::text]))", name: "products_unit_code_check"
  end

  create_table "professional_addresses", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "professional_customer_id", null: false
    t.string "purpose", null: false
    t.text "address", null: false
    t.text "instructions", default: "", null: false
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id", "professional_customer_id"], name: "index_professional_addresses_identity", unique: true
    t.index ["professional_customer_id", "archived_at"], name: "idx_on_professional_customer_id_archived_at_50db7b05d5"
    t.index ["professional_customer_id"], name: "index_professional_addresses_on_professional_customer_id"
    t.index ["shop_id"], name: "index_professional_addresses_on_shop_id"
    t.check_constraint "purpose::text = ANY (ARRAY['delivery'::character varying::text, 'billing'::character varying::text])", name: "professional_addresses_purpose_check"
  end

  create_table "professional_contacts", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "professional_customer_id", null: false
    t.string "name", null: false
    t.string "email_address", null: false
    t.string "phone"
    t.string "functions", default: [], null: false, array: true
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id", "professional_customer_id"], name: "index_professional_contacts_identity", unique: true
    t.index ["professional_customer_id", "archived_at"], name: "idx_on_professional_customer_id_archived_at_1fb02218cb"
    t.index ["professional_customer_id"], name: "index_professional_contacts_on_professional_customer_id"
    t.index ["shop_id"], name: "index_professional_contacts_on_shop_id"
    t.check_constraint "functions <@ ARRAY['ordering'::character varying, 'delivery'::character varying, 'accounting'::character varying, 'billing'::character varying] AND cardinality(functions) > 0", name: "professional_contacts_functions_check"
  end

  create_table "professional_customer_accesses", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "professional_customer_id", null: false
    t.bigint "user_id", null: false
    t.boolean "can_order", default: false, null: false
    t.boolean "can_view_deliveries", default: false, null: false
    t.boolean "can_view_invoice_drafts", default: false, null: false
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["professional_customer_id", "user_id"], name: "index_professional_accesses_customer_user", unique: true
    t.index ["professional_customer_id"], name: "idx_on_professional_customer_id_0962c2cdd7"
    t.index ["shop_id"], name: "index_professional_customer_accesses_on_shop_id"
    t.index ["user_id", "revoked_at"], name: "index_professional_customer_accesses_on_user_id_and_revoked_at"
    t.index ["user_id"], name: "index_professional_customer_accesses_on_user_id"
  end

  create_table "professional_customer_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "professional_customer_id", null: false
    t.bigint "actor_id"
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.string "action", null: false
    t.jsonb "changed_fields", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_professional_customer_events_on_actor_id"
    t.index ["professional_customer_id", "created_at"], name: "index_professional_events_customer_time"
    t.index ["shop_id"], name: "index_professional_customer_events_on_shop_id"
  end

  create_table "professional_customers", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.string "name", null: false
    t.string "reference"
    t.text "commercial_terms", default: "", null: false
    t.text "payment_terms", default: "", null: false
    t.text "instructions", default: "", null: false
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id"], name: "index_professional_customers_on_id_and_shop_id", unique: true
    t.index ["shop_id", "archived_at"], name: "index_professional_customers_on_shop_id_and_archived_at"
    t.index ["shop_id"], name: "index_professional_customers_on_shop_id"
  end

  create_table "retention_holds", force: :cascade do |t|
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.string "reason", null: false
    t.bigint "placed_by_id"
    t.datetime "placed_at", null: false
    t.datetime "released_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["placed_by_id"], name: "index_retention_holds_on_placed_by_id"
    t.index ["record_type", "record_id"], name: "index_retention_holds_on_active_record", where: "(released_at IS NULL)"
    t.check_constraint "released_at IS NOT NULL OR placed_by_id IS NOT NULL", name: "retention_holds_active_actor_required"
  end

  create_table "retention_purge_logs", force: :cascade do |t|
    t.string "category", null: false
    t.datetime "ran_at", null: false
    t.integer "purged_count", default: 0, null: false
    t.integer "held_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["category", "ran_at"], name: "index_retention_purge_logs_on_category_and_ran_at"
    t.index ["ran_at"], name: "index_retention_purge_logs_on_ran_at"
  end

  create_table "security_events", force: :cascade do |t|
    t.string "event_type", null: false
    t.bigint "subject_user_id"
    t.string "recorded_by", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["occurred_at"], name: "index_security_events_on_occurred_at"
    t.index ["subject_user_id", "occurred_at"], name: "index_security_events_on_subject_user_id_and_occurred_at"
  end

  create_table "seller_application_classifications", force: :cascade do |t|
    t.string "classification_type", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["classification_type", "active"], name: "idx_on_classification_type_active_cb5b8d9da2"
    t.index ["classification_type", "name"], name: "index_seller_application_classifications_on_type_and_name", unique: true
  end

  create_table "seller_application_documents", force: :cascade do |t|
    t.bigint "seller_application_version_id", null: false
    t.bigint "seller_document_requirement_id"
    t.string "requirement_name", null: false
    t.string "scan_status", default: "pending", null: false
    t.string "scan_result"
    t.datetime "scanned_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "replaces_document_id"
    t.index ["replaces_document_id"], name: "index_seller_documents_on_replacement", unique: true, where: "(replaces_document_id IS NOT NULL)"
    t.index ["seller_application_version_id"], name: "index_seller_documents_on_version"
    t.index ["seller_document_requirement_id"], name: "idx_on_seller_document_requirement_id_badd096c06"
    t.check_constraint "scan_status::text = ANY (ARRAY['pending'::character varying::text, 'clean'::character varying::text, 'rejected'::character varying::text])", name: "seller_application_documents_scan_status_check"
  end

  create_table "seller_application_events", force: :cascade do |t|
    t.bigint "seller_application_id", null: false
    t.bigint "seller_application_version_id"
    t.bigint "actor_id"
    t.string "event_type", null: false
    t.string "from_status"
    t.string "to_status"
    t.text "reason"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_seller_application_events_on_actor_id"
    t.index ["seller_application_id", "occurred_at"], name: "index_seller_application_events_on_application_and_time"
    t.index ["seller_application_id"], name: "index_seller_application_events_on_seller_application_id"
    t.index ["seller_application_version_id"], name: "idx_on_seller_application_version_id_e5cf5c8990"
  end

  create_table "seller_application_versions", force: :cascade do |t|
    t.bigint "seller_application_id", null: false
    t.integer "version_number", null: false
    t.bigint "legal_form_id"
    t.bigint "activity_id"
    t.string "contact_name"
    t.string "contact_email"
    t.string "contact_phone"
    t.string "business_name"
    t.string "siret"
    t.string "vat_number"
    t.text "activity_description"
    t.string "address_line_1"
    t.string "address_line_2"
    t.string "postal_code"
    t.string "city"
    t.text "products_description"
    t.datetime "submitted_at"
    t.jsonb "document_requirements_snapshot", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["activity_id"], name: "index_seller_application_versions_on_activity_id"
    t.index ["legal_form_id"], name: "index_seller_application_versions_on_legal_form_id"
    t.index ["seller_application_id", "version_number"], name: "index_seller_application_versions_on_application_and_number", unique: true
    t.index ["seller_application_id"], name: "index_seller_application_versions_on_seller_application_id"
  end

  create_table "seller_applications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "status", default: "draft", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_seller_applications_on_user_id", unique: true
    t.check_constraint "status::text = ANY (ARRAY['draft'::character varying::text, 'under_review'::character varying::text, 'changes_requested'::character varying::text, 'accepted'::character varying::text, 'rejected'::character varying::text])", name: "seller_applications_status_check"
  end

  create_table "seller_document_requirements", force: :cascade do |t|
    t.bigint "legal_form_id"
    t.bigint "activity_id"
    t.string "name", null: false
    t.text "description", null: false
    t.boolean "required", default: true, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["activity_id"], name: "index_seller_document_requirements_on_activity_id"
    t.index ["legal_form_id", "activity_id", "active"], name: "index_seller_document_requirements_on_scope_and_status"
    t.index ["legal_form_id"], name: "index_seller_document_requirements_on_legal_form_id"
  end

  create_table "seller_export_outboxes", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "seller_export_render_admission_id", null: false
    t.datetime "dispatch_after", null: false
    t.datetime "last_enqueued_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["dispatch_after"], name: "index_seller_export_outboxes_on_dispatch_after"
    t.index ["seller_export_render_admission_id"], name: "idx_on_seller_export_render_admission_id_913002d8c8", unique: true
    t.index ["shop_id"], name: "index_seller_export_outboxes_on_shop_id"
  end

  create_table "seller_export_render_admissions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.bigint "session_id"
    t.bigint "captured_session_id", null: false
    t.integer "seller_export_render_slot_id"
    t.bigint "shop_context_version", null: false
    t.bigint "membership_id"
    t.bigint "domain_permission_id"
    t.bigint "exports_permission_id"
    t.string "domain", null: false
    t.string "format", null: false
    t.date "from_date"
    t.date "to_date"
    t.uuid "fencing_token", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "released_at"
    t.index ["fencing_token"], name: "index_seller_export_render_admissions_on_fencing_token", unique: true
    t.index ["id", "shop_id"], name: "index_seller_export_render_admissions_on_id_and_shop_id", unique: true
    t.index ["seller_export_render_slot_id"], name: "idx_on_seller_export_render_slot_id_bbffed3b5d", unique: true
    t.index ["session_id"], name: "index_seller_export_render_admissions_on_session_id"
    t.index ["shop_id"], name: "index_seller_export_render_admissions_on_shop_id", unique: true, where: "(released_at IS NULL)"
    t.index ["user_id"], name: "index_seller_export_render_admissions_on_user_id"
    t.check_constraint "captured_session_id > 0", name: "seller_export_render_admissions_session"
    t.check_constraint "domain::text = 'orders'::text AND from_date IS NOT NULL AND to_date IS NOT NULL AND to_date >= from_date AND (to_date - from_date) < 90 OR domain::text = 'professional_customers'::text AND from_date IS NULL AND to_date IS NULL", name: "seller_export_render_admissions_domain"
    t.check_constraint "format::text = ANY (ARRAY['csv'::character varying::text, 'pdf'::character varying::text])", name: "seller_export_render_admissions_format"
    t.check_constraint "membership_id IS NULL AND domain_permission_id IS NULL AND exports_permission_id IS NULL OR membership_id IS NOT NULL AND domain_permission_id IS NOT NULL AND exports_permission_id IS NOT NULL", name: "seller_export_render_admissions_permissions"
    t.check_constraint "released_at IS NULL AND seller_export_render_slot_id IS NOT NULL OR released_at IS NOT NULL AND seller_export_render_slot_id IS NULL", name: "seller_export_render_admissions_occupancy"
    t.check_constraint "shop_context_version > 0", name: "seller_export_render_admissions_context"
  end

  create_table "seller_export_render_claims", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "seller_export_render_admission_id", null: false
    t.uuid "owner_token", null: false
    t.uuid "fencing_token", null: false
    t.datetime "captured_at"
    t.datetime "published_at"
    t.datetime "failed_at"
    t.string "failure_class"
    t.bigint "blob_id"
    t.string "staged_blob_key"
    t.bigint "published_export_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["blob_id"], name: "index_seller_export_render_claims_on_blob_id"
    t.index ["owner_token"], name: "index_seller_export_render_claims_on_owner_token", unique: true
    t.index ["seller_export_render_admission_id"], name: "idx_on_seller_export_render_admission_id_f417ae5ed2", unique: true
    t.index ["shop_id", "published_export_id"], name: "idx_seller_export_claims_on_shop_and_publication", where: "(published_export_id IS NOT NULL)"
    t.index ["shop_id"], name: "index_seller_export_render_claims_on_shop_id"
    t.check_constraint "NOT (published_at IS NOT NULL AND failed_at IS NOT NULL)", name: "seller_export_render_claims_terminal"
    t.check_constraint "published_at IS NULL OR captured_at IS NOT NULL AND published_export_id IS NOT NULL", name: "seller_export_render_claims_publication"
  end

  create_table "seller_export_render_slots", id: :serial, force: :cascade do |t|
    t.check_constraint "id = ANY (ARRAY[1, 2])", name: "seller_export_render_slots_fixed_ids"
  end

  create_table "seller_indicator_export_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "actor_id", null: false
    t.string "kind", null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_seller_indicator_export_events_on_actor_id"
    t.index ["shop_id", "created_at", "id"], name: "index_seller_indicator_export_events_for_history"
    t.index ["shop_id"], name: "index_seller_indicator_export_events_on_shop_id"
    t.check_constraint "kind::text = 'indicators_csv_pdf'::text", name: "seller_indicator_export_events_kind_check"
  end

  create_table "seller_order_export_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "actor_id", null: false
    t.string "kind", null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_seller_order_export_events_on_actor_id"
    t.index ["shop_id", "created_at", "id"], name: "index_seller_order_export_events_for_history"
    t.index ["shop_id"], name: "index_seller_order_export_events_on_shop_id"
    t.check_constraint "kind::text = ANY (ARRAY['orders_csv'::character varying::text, 'orders_pdf'::character varying::text])", name: "seller_order_export_events_kind_check"
  end

  create_table "seller_order_export_items", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "seller_order_export_id", null: false
    t.bigint "order_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["order_id"], name: "index_seller_order_export_items_on_order_id"
    t.index ["seller_order_export_id", "order_id"], name: "index_seller_order_export_items_on_export_and_order", unique: true
    t.index ["shop_id"], name: "index_seller_order_export_items_on_shop_id"
  end

  create_table "seller_order_exports", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.bigint "session_id"
    t.bigint "shop_context_version", null: false
    t.bigint "membership_id"
    t.bigint "orders_permission_id"
    t.bigint "exports_permission_id"
    t.integer "source_count", null: false
    t.datetime "expires_at", null: false
    t.datetime "invalidated_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "ready_at"
    t.datetime "snapshot_at"
    t.index ["expires_at"], name: "index_seller_order_exports_on_expires_at"
    t.index ["id", "shop_id"], name: "index_seller_order_exports_on_id_and_shop_id", unique: true
    t.index ["invalidated_at"], name: "index_seller_order_exports_on_invalidated_at", where: "(invalidated_at IS NOT NULL)"
    t.index ["session_id"], name: "index_seller_order_exports_on_session_id"
    t.index ["shop_id"], name: "index_seller_order_exports_on_shop_id"
    t.index ["user_id"], name: "index_seller_order_exports_on_user_id"
    t.check_constraint "shop_context_version >= 0 AND source_count >= 0", name: "seller_order_exports_counts_check"
  end

  create_table "seller_professional_customer_export_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "actor_id", null: false
    t.string "kind", null: false
    t.datetime "created_at", null: false
    t.index ["actor_id"], name: "index_seller_professional_customer_export_events_on_actor_id"
    t.index ["shop_id", "created_at", "id"], name: "index_seller_pro_customer_export_events_history"
    t.index ["shop_id"], name: "index_seller_professional_customer_export_events_on_shop_id"
    t.check_constraint "kind::text = ANY (ARRAY['professional_customers_csv'::character varying::text, 'professional_customers_pdf'::character varying::text])", name: "seller_pro_customer_export_events_kind_check"
  end

  create_table "seller_professional_customer_export_items", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "seller_professional_customer_export_id", null: false
    t.bigint "professional_customer_id", null: false
    t.datetime "source_updated_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["professional_customer_id"], name: "index_seller_pro_customer_export_items_customer"
    t.index ["seller_professional_customer_export_id", "professional_customer_id"], name: "index_seller_pro_customer_export_items_identity", unique: true
    t.index ["shop_id"], name: "index_seller_professional_customer_export_items_on_shop_id"
  end

  create_table "seller_professional_customer_exports", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.bigint "session_id"
    t.bigint "shop_context_version", null: false
    t.bigint "membership_id"
    t.bigint "professional_customers_permission_id"
    t.bigint "exports_permission_id"
    t.integer "source_count", null: false
    t.datetime "expires_at", null: false
    t.datetime "invalidated_at"
    t.datetime "ready_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "snapshot_at"
    t.index ["expires_at"], name: "index_seller_pro_customer_exports_expiry"
    t.index ["id", "shop_id"], name: "index_seller_pro_customer_exports_identity", unique: true
    t.index ["invalidated_at"], name: "index_seller_pro_customer_exports_invalidated", where: "(invalidated_at IS NOT NULL)"
    t.index ["session_id"], name: "index_seller_professional_customer_exports_on_session_id"
    t.index ["shop_id"], name: "index_seller_professional_customer_exports_on_shop_id"
    t.index ["user_id"], name: "index_seller_professional_customer_exports_on_user_id"
    t.check_constraint "shop_context_version >= 0 AND source_count >= 0", name: "seller_pro_customer_exports_counts_check"
  end

  create_table "service_notification_events", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "product_inventory_id"
    t.string "kind", null: false
    t.string "event_key", null: false
    t.string "email_status", default: "not_applicable", null: false
    t.integer "email_attempts", default: 0, null: false
    t.datetime "email_attempted_at"
    t.string "last_error_code"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "shop_id"
    t.bigint "billing_incident_id"
    t.index ["billing_incident_id", "shop_id"], name: "index_service_events_billing_incident_fk"
    t.index ["billing_incident_id", "user_id"], name: "index_service_events_billing_incident_recipient", unique: true, where: "(billing_incident_id IS NOT NULL)"
    t.index ["email_status", "id"], name: "index_service_notification_events_on_email_status_and_id"
    t.index ["event_key"], name: "index_service_notification_events_on_event_key", unique: true
    t.index ["product_inventory_id"], name: "index_service_notification_events_on_product_inventory_id"
    t.index ["user_id"], name: "index_service_notification_events_on_user_id"
    t.check_constraint "(email_status::text = ANY (ARRAY['not_applicable'::character varying::text, 'pending'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'failed'::character varying::text, 'suppressed'::character varying::text, 'unknown'::character varying::text])) AND email_attempts >= 0", name: "service_notification_events_delivery"
    t.check_constraint "kind::text = 'billing_incident'::text AND billing_incident_id IS NOT NULL AND shop_id IS NOT NULL OR kind::text <> 'billing_incident'::text AND billing_incident_id IS NULL AND shop_id IS NULL", name: "service_notification_events_billing_source"
    t.check_constraint "kind::text = 'stock_low'::text AND product_inventory_id IS NOT NULL AND email_status::text <> 'not_applicable'::text OR kind::text = 'password_changed'::text AND product_inventory_id IS NULL AND email_status::text <> 'not_applicable'::text OR (kind::text <> ALL (ARRAY['stock_low'::character varying::text, 'password_changed'::character varying::text])) AND product_inventory_id IS NULL AND email_status::text = 'not_applicable'::text", name: "service_notification_events_source"
    t.check_constraint "kind::text = ANY (ARRAY['email_verification_requested'::character varying, 'email_change_requested'::character varying, 'secondary_email_requested'::character varying, 'password_reset_requested'::character varying, 'password_changed'::character varying, 'stock_low'::character varying, 'billing_incident'::character varying]::text[])", name: "service_notification_events_kind"
  end

  create_table "sessions", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "mfa_verified_at"
    t.datetime "last_activity_at"
    t.boolean "restricted", default: false, null: false
    t.bigint "selected_shop_id"
    t.bigint "shop_context_version", default: 0, null: false
    t.bigint "admin_moderation_generation", default: 0, null: false
    t.index ["selected_shop_id"], name: "index_sessions_on_selected_shop_id"
    t.index ["user_id"], name: "index_sessions_on_user_id"
    t.check_constraint "shop_context_version >= 0", name: "sessions_shop_context_version_check"
  end

  create_table "shop_follows", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_id"], name: "index_shop_follows_on_shop_id"
    t.index ["user_id", "shop_id"], name: "index_shop_follows_on_user_id_and_shop_id", unique: true
    t.index ["user_id"], name: "index_shop_follows_on_user_id"
  end

  create_table "shop_media", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id"
    t.bigint "blob_id"
    t.string "kind", null: false
    t.string "scan_status", default: "pending", null: false
    t.string "scan_result"
    t.datetime "scanned_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "alt_text", limit: 200, null: false
    t.index ["blob_id"], name: "index_shop_media_on_blob_id", unique: true
    t.index ["product_id"], name: "index_shop_media_on_product_id"
    t.index ["shop_id", "kind", "product_id", "scan_status"], name: "index_shop_media_on_limits"
    t.index ["shop_id"], name: "index_shop_media_on_active_logo", unique: true, where: "(((kind)::text = 'logo'::text) AND ((scan_status)::text <> 'rejected'::text))"
    t.index ["shop_id"], name: "index_shop_media_on_shop_id"
    t.check_constraint "(kind::text = 'product_image'::text) = (product_id IS NOT NULL)", name: "shop_media_product_kind"
    t.check_constraint "(scan_status::text = 'rejected'::text) = (blob_id IS NULL)", name: "shop_media_blob_status"
    t.check_constraint "kind::text = ANY (ARRAY['logo'::character varying::text, 'shop_photo'::character varying::text, 'product_image'::character varying::text])", name: "shop_media_kind"
    t.check_constraint "scan_status::text = ANY (ARRAY['pending'::character varying::text, 'clean'::character varying::text, 'rejected'::character varying::text])", name: "shop_media_scan_status"
  end

  create_table "shop_posts", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["shop_id", "created_at"], name: "index_shop_posts_on_shop_id_and_created_at"
    t.index ["shop_id"], name: "index_shop_posts_on_shop_id"
  end

  create_table "shop_staff_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "actor_id"
    t.bigint "subject_user_id"
    t.bigint "shop_staff_membership_id"
    t.uuid "invitation_reference"
    t.string "action", null: false
    t.string "permission"
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_shop_staff_events_on_actor_id"
    t.index ["invitation_reference"], name: "index_shop_staff_events_on_invitation_reference"
    t.index ["shop_id", "occurred_at"], name: "index_shop_staff_events_on_shop_id_and_occurred_at"
    t.index ["shop_staff_membership_id"], name: "index_shop_staff_events_on_shop_staff_membership_id"
    t.index ["subject_user_id"], name: "index_shop_staff_events_on_subject_user_id"
    t.check_constraint "(action::text = ANY (ARRAY['granted'::character varying::text, 'withdrawn'::character varying::text])) = (permission IS NOT NULL) OR action::text = 'invited'::text", name: "shop_staff_events_permission_check"
    t.check_constraint "action::text = ANY (ARRAY['invited'::character varying::text, 'invitation_revoked'::character varying::text, 'invitation_expired'::character varying::text, 'accepted'::character varying::text, 'granted'::character varying::text, 'withdrawn'::character varying::text, 'revoked'::character varying::text])", name: "shop_staff_events_action_check"
    t.check_constraint "actor_id IS NOT NULL OR action::text = 'invitation_expired'::text", name: "shop_staff_events_actor_check"
    t.check_constraint "permission IS NULL OR (permission::text = ANY (ARRAY['catalog'::character varying::text, 'stock'::character varying::text, 'orders'::character varying::text, 'deliveries'::character varying::text, 'payments'::character varying::text, 'messaging'::character varying::text, 'communications'::character varying::text, 'group_offers'::character varying::text, 'professional_customers'::character varying::text, 'invoice_drafts'::character varying::text, 'exports'::character varying::text, 'staff'::character varying::text]))", name: "shop_staff_events_permission_value_check"
  end

  create_table "shop_staff_invitations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "invited_by_id", null: false
    t.string "recipient_email", null: false
    t.string "token_digest", null: false
    t.string "permissions", default: [], null: false, array: true
    t.uuid "invitation_reference", null: false
    t.datetime "expires_at", null: false
    t.datetime "accepted_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_shop_staff_invitations_on_expires_at"
    t.index ["id", "shop_id"], name: "index_shop_staff_invitations_on_id_and_shop_id", unique: true
    t.index ["invitation_reference"], name: "index_shop_staff_invitations_on_invitation_reference", unique: true
    t.index ["invited_by_id"], name: "index_shop_staff_invitations_on_invited_by_id"
    t.index ["shop_id", "created_at"], name: "index_shop_staff_invitations_on_shop_id_and_created_at"
    t.index ["shop_id", "recipient_email", "expires_at"], name: "index_shop_staff_invitations_on_shop_recipient_expiry"
    t.index ["token_digest"], name: "index_shop_staff_invitations_on_token_digest", unique: true
    t.check_constraint "accepted_at IS NULL OR revoked_at IS NULL", name: "shop_staff_invitations_terminal_check"
    t.check_constraint "char_length(recipient_email::text) <= 254", name: "shop_staff_invitations_email_length_check"
    t.check_constraint "expires_at > created_at", name: "shop_staff_invitations_expiry_check"
    t.check_constraint "permissions <@ ARRAY['catalog'::character varying, 'stock'::character varying, 'orders'::character varying, 'deliveries'::character varying, 'payments'::character varying, 'messaging'::character varying, 'communications'::character varying, 'group_offers'::character varying, 'professional_customers'::character varying, 'invoice_drafts'::character varying, 'exports'::character varying, 'staff'::character varying]", name: "shop_staff_invitations_permissions_check"
  end

  create_table "shop_staff_memberships", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "user_id", null: false
    t.string "status", default: "active", null: false
    t.datetime "accepted_at", null: false
    t.datetime "revoked_at"
    t.bigint "revoked_by_id"
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id"], name: "index_shop_staff_memberships_on_id_and_shop_id", unique: true
    t.index ["revoked_by_id"], name: "index_shop_staff_memberships_on_revoked_by_id"
    t.index ["shop_id", "user_id"], name: "index_shop_staff_memberships_on_shop_id_and_user_id", unique: true
    t.index ["user_id", "status"], name: "index_shop_staff_memberships_on_user_id_and_status"
    t.check_constraint "status::text = 'active'::text AND revoked_at IS NULL AND revoked_by_id IS NULL OR status::text = 'revoked'::text AND revoked_at IS NOT NULL", name: "shop_staff_memberships_status_check"
  end

  create_table "shop_staff_permissions", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "shop_staff_membership_id", null: false
    t.string "permission", null: false
    t.bigint "granted_by_id", null: false
    t.datetime "granted_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["granted_by_id"], name: "index_shop_staff_permissions_on_granted_by_id"
    t.index ["shop_id"], name: "index_shop_staff_permissions_on_shop_id"
    t.index ["shop_staff_membership_id", "permission"], name: "index_shop_staff_permissions_on_membership_and_permission", unique: true
    t.check_constraint "permission::text = ANY (ARRAY['catalog'::character varying::text, 'stock'::character varying::text, 'orders'::character varying::text, 'deliveries'::character varying::text, 'payments'::character varying::text, 'messaging'::character varying::text, 'communications'::character varying::text, 'group_offers'::character varying::text, 'professional_customers'::character varying::text, 'invoice_drafts'::character varying::text, 'exports'::character varying::text, 'staff'::character varying::text])", name: "shop_staff_permissions_permission_check"
  end

  create_table "shops", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "seller_application_id", null: false
    t.string "name", null: false
    t.text "description"
    t.string "contact_email"
    t.string "contact_phone"
    t.string "address_line_1"
    t.string "address_line_2"
    t.string "postal_code"
    t.string "city"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "closed_at"
    t.bigint "municipality_id"
    t.index ["closed_at"], name: "index_shops_on_closed_at"
    t.index ["municipality_id"], name: "index_shops_on_municipality_id"
    t.index ["seller_application_id"], name: "index_shops_on_seller_application_id", unique: true
    t.index ["user_id"], name: "index_shops_on_user_id", unique: true
  end

  create_table "sms_attempts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "user_phone_contact_id", null: false
    t.bigint "sms_budget_reservation_id", null: false
    t.bigint "related_attempt_id"
    t.string "operation", null: false
    t.string "status", default: "reserved", null: false
    t.string "idempotency_key", null: false
    t.integer "contact_revision", null: false
    t.string "phone_digest", null: false
    t.string "request_digest"
    t.string "callback_token_digest"
    t.string "provider_reference"
    t.string "provider_status"
    t.datetime "claimed_at"
    t.string "claimed_by"
    t.datetime "emitted_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["callback_token_digest"], name: "index_sms_attempts_on_callback_token_digest", unique: true, where: "(callback_token_digest IS NOT NULL)"
    t.index ["idempotency_key"], name: "index_sms_attempts_on_idempotency_key", unique: true
    t.index ["provider_reference"], name: "index_sms_attempts_unique_message_reference", unique: true, where: "((provider_reference)::text ~~ 'SM%'::text)"
    t.index ["related_attempt_id"], name: "index_sms_attempts_on_related_attempt_id"
    t.index ["sms_budget_reservation_id"], name: "index_sms_attempts_on_sms_budget_reservation_id"
    t.index ["sms_budget_reservation_id"], name: "index_sms_attempts_unique_budget_owner", unique: true, where: "((operation)::text <> 'verification_check'::text)"
    t.index ["user_id", "created_at"], name: "index_sms_attempts_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_sms_attempts_on_user_id"
    t.index ["user_phone_contact_id"], name: "index_sms_attempts_on_user_phone_contact_id"
    t.check_constraint "contact_revision > 0", name: "sms_attempts_contact_revision_check"
    t.check_constraint "operation::text = 'delivery'::text AND callback_token_digest IS NOT NULL OR operation::text <> 'delivery'::text AND callback_token_digest IS NULL", name: "sms_attempts_callback_token_check"
    t.check_constraint "operation::text = ANY (ARRAY['verification_start'::character varying::text, 'verification_check'::character varying::text, 'delivery'::character varying::text])", name: "sms_attempts_operation_check"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying::text, 'claimed'::character varying::text, 'uncertain'::character varying::text, 'pending'::character varying::text, 'approved'::character varying::text, 'accepted'::character varying::text, 'queued'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'delivered'::character varying::text, 'undelivered'::character varying::text, 'failed'::character varying::text, 'canceled'::character varying::text, 'rejected'::character varying::text, 'cancelled'::character varying::text, 'reconciled'::character varying::text, 'contradiction'::character varying::text])", name: "sms_attempts_status_check"
  end

  create_table "sms_budget_buckets", force: :cascade do |t|
    t.bigint "sms_budget_period_id", null: false
    t.string "scope_kind", null: false
    t.string "scope_key", null: false
    t.bigint "limit_units", null: false
    t.bigint "reserved_units", default: 0, null: false
    t.bigint "committed_units", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["sms_budget_period_id", "scope_kind", "scope_key"], name: "index_sms_budget_buckets_on_period_scope", unique: true
    t.index ["sms_budget_period_id"], name: "index_sms_budget_buckets_on_sms_budget_period_id"
    t.check_constraint "limit_units > 0 AND reserved_units >= 0 AND committed_units >= 0 AND (reserved_units + committed_units) <= limit_units", name: "sms_budget_buckets_amounts_check"
    t.check_constraint "scope_kind::text = ANY (ARRAY['global'::character varying::text, 'user'::character varying::text, 'number'::character varying::text])", name: "sms_budget_buckets_scope_check"
  end

  create_table "sms_budget_periods", force: :cascade do |t|
    t.string "period_key", null: false
    t.string "currency", limit: 3, null: false
    t.integer "unit_exponent", null: false
    t.string "mode", null: false
    t.datetime "starts_at", null: false
    t.datetime "ends_at", null: false
    t.bigint "global_limit_units", null: false
    t.bigint "user_limit_units", null: false
    t.bigint "number_limit_units", null: false
    t.string "approval_reference"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["mode", "currency", "period_key"], name: "index_sms_budget_periods_on_mode_currency_period", unique: true
    t.check_constraint "currency::text ~ '^[A-Z]{3}$'::text", name: "sms_budget_periods_currency_check"
    t.check_constraint "global_limit_units > 0 AND user_limit_units > 0 AND number_limit_units > 0", name: "sms_budget_periods_limits_check"
    t.check_constraint "mode::text = 'test'::text OR approval_reference IS NOT NULL AND length(btrim(approval_reference::text)) > 0", name: "sms_budget_periods_approval_check"
    t.check_constraint "mode::text = ANY (ARRAY['test'::character varying::text, 'approved'::character varying::text])", name: "sms_budget_periods_mode_check"
    t.check_constraint "starts_at < ends_at", name: "sms_budget_periods_range_check"
    t.check_constraint "unit_exponent >= 0 AND unit_exponent <= 3", name: "sms_budget_periods_unit_exponent_check"
  end

  create_table "sms_budget_reservations", force: :cascade do |t|
    t.bigint "sms_budget_period_id", null: false
    t.bigint "user_id", null: false
    t.string "idempotency_key", null: false
    t.string "phone_digest", null: false
    t.bigint "amount_units", null: false
    t.string "status", default: "reserved", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["idempotency_key"], name: "index_sms_budget_reservations_on_idempotency_key", unique: true
    t.index ["sms_budget_period_id", "user_id", "status"], name: "index_sms_budget_reservations_on_period_user_status"
    t.index ["sms_budget_period_id"], name: "index_sms_budget_reservations_on_sms_budget_period_id"
    t.index ["user_id"], name: "index_sms_budget_reservations_on_user_id"
    t.check_constraint "amount_units > 0", name: "sms_budget_reservations_amount_check"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying::text, 'uncertain'::character varying::text, 'committed'::character varying::text, 'released'::character varying::text])", name: "sms_budget_reservations_status_check"
  end

  create_table "sms_callback_inboxes", force: :cascade do |t|
    t.bigint "sms_attempt_id"
    t.string "event_digest", null: false
    t.string "correlation_digest"
    t.string "provider_reference"
    t.string "provider_status", null: false
    t.string "error_code"
    t.string "disposition", default: "received", null: false
    t.datetime "received_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "origin_digest", null: false
    t.index ["event_digest"], name: "index_sms_callback_inboxes_on_event_digest", unique: true
    t.index ["origin_digest"], name: "index_sms_callback_inboxes_on_origin_digest"
    t.index ["sms_attempt_id", "received_at"], name: "index_sms_callback_inboxes_on_sms_attempt_id_and_received_at"
    t.index ["sms_attempt_id"], name: "index_sms_callback_inboxes_on_sms_attempt_id"
    t.check_constraint "disposition::text = ANY (ARRAY['received'::character varying::text, 'applied'::character varying::text, 'stale'::character varying::text, 'unmatched'::character varying::text, 'contradiction'::character varying::text])", name: "sms_callback_inboxes_disposition_check"
    t.check_constraint "error_code IS NULL OR error_code::text ~ '^[0-9]{1,10}$'::text", name: "sms_callback_inboxes_error_code_check"
    t.check_constraint "origin_digest::text ~ '^[0-9a-f]{64}$'::text", name: "sms_callback_inboxes_origin_digest_check"
    t.check_constraint "provider_status::text = ANY (ARRAY['accepted'::character varying::text, 'queued'::character varying::text, 'sending'::character varying::text, 'sent'::character varying::text, 'delivered'::character varying::text, 'undelivered'::character varying::text, 'failed'::character varying::text, 'canceled'::character varying::text])", name: "sms_callback_inboxes_provider_status_check"
  end

  create_table "sms_delivery_reconciliation_events", force: :cascade do |t|
    t.bigint "sms_attempt_id", null: false
    t.bigint "actor_id", null: false
    t.string "action", null: false
    t.string "previous_status", null: false
    t.string "resulting_status", null: false
    t.string "attestation", null: false
    t.string "reason", limit: 500, null: false
    t.string "evidence_reference", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_sms_delivery_reconciliation_events_on_actor_id"
    t.index ["sms_attempt_id", "created_at", "id"], name: "index_sms_delivery_reconciliation_events_history"
    t.index ["sms_attempt_id"], name: "index_sms_delivery_reconciliation_events_on_sms_attempt_id"
    t.check_constraint "action::text = ANY (ARRAY['confirm_delivered'::character varying::text, 'confirm_not_charged'::character varying::text])", name: "sms_delivery_reconciliation_events_action_check"
    t.check_constraint "length(btrim(attestation::text)) > 0 AND length(btrim(reason::text)) > 0 AND length(btrim(evidence_reference::text)) > 0", name: "sms_delivery_reconciliation_events_text_check"
  end

  create_table "stock_movements", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "product_inventory_id", null: false
    t.bigint "stock_reservation_id"
    t.bigint "actor_id"
    t.string "movement_type", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.decimal "on_hand_delta", precision: 12, scale: 3, default: "0.0", null: false
    t.string "reason", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_stock_movements_on_actor_id"
    t.index ["product_id"], name: "index_stock_movements_on_product_id"
    t.index ["product_inventory_id"], name: "index_stock_movements_on_product_inventory_id"
    t.index ["shop_id", "product_id", "created_at"], name: "index_stock_movements_on_shop_product_created"
    t.index ["shop_id"], name: "index_stock_movements_on_shop_id"
    t.index ["stock_reservation_id"], name: "index_stock_movements_on_stock_reservation_id"
    t.check_constraint "(movement_type::text <> ALL (ARRAY['reservation'::character varying::text, 'allocation'::character varying::text, 'release'::character varying::text])) OR on_hand_delta = 0::numeric", name: "stock_movements_commitment_delta"
    t.check_constraint "actor_id IS NOT NULL OR stock_reservation_id IS NOT NULL AND (movement_type::text = ANY (ARRAY['reservation'::character varying::text, 'allocation'::character varying::text, 'release'::character varying::text, 'fulfillment'::character varying::text]))", name: "stock_movements_anonymous_only_for_reservation"
    t.check_constraint "movement_type::text <> 'correction'::text OR on_hand_delta <> 0::numeric AND abs(on_hand_delta) = quantity", name: "stock_movements_correction_delta"
    t.check_constraint "movement_type::text <> 'fulfillment'::text OR on_hand_delta = (- quantity)", name: "stock_movements_fulfillment_delta"
    t.check_constraint "movement_type::text <> 'receipt'::text OR on_hand_delta = quantity", name: "stock_movements_receipt_delta"
    t.check_constraint "movement_type::text = ANY (ARRAY['receipt'::character varying::text, 'correction'::character varying::text, 'reservation'::character varying::text, 'allocation'::character varying::text, 'release'::character varying::text, 'fulfillment'::character varying::text])", name: "stock_movements_type_check"
    t.check_constraint "quantity > 0::numeric", name: "stock_movements_quantity_positive"
  end

  create_table "stock_reservations", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "product_id", null: false
    t.bigint "product_inventory_id", null: false
    t.bigint "actor_id"
    t.string "idempotency_key", null: false
    t.decimal "quantity", precision: 12, scale: 3, null: false
    t.string "status", default: "reserved", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_stock_reservations_on_actor_id"
    t.index ["id", "shop_id", "product_id"], name: "index_stock_reservations_on_id_shop_product", unique: true
    t.index ["id", "shop_id"], name: "index_stock_reservations_on_id_and_shop_id", unique: true
    t.index ["product_id"], name: "index_stock_reservations_on_product_id"
    t.index ["product_inventory_id", "idempotency_key"], name: "index_stock_reservations_on_inventory_and_key", unique: true
    t.index ["product_inventory_id"], name: "index_stock_reservations_on_product_inventory_id"
    t.index ["shop_id", "product_id", "status"], name: "index_stock_reservations_on_shop_product_status"
    t.index ["shop_id"], name: "index_stock_reservations_on_shop_id"
    t.check_constraint "actor_id IS NOT NULL OR (status::text = ANY (ARRAY['released'::character varying::text, 'fulfilled'::character varying::text]))", name: "stock_reservations_anonymous_only_when_terminal"
    t.check_constraint "quantity > 0::numeric", name: "stock_reservations_quantity_positive"
    t.check_constraint "status::text = ANY (ARRAY['reserved'::character varying::text, 'allocated'::character varying::text, 'released'::character varying::text, 'fulfilled'::character varying::text])", name: "stock_reservations_status_check"
  end

  create_table "user_phone_contacts", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.text "phone_number", null: false
    t.integer "revision", default: 1, null: false
    t.datetime "verified_at"
    t.datetime "sms_consent_at"
    t.integer "sms_consent_revision"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id"], name: "index_user_phone_contacts_on_user_id", unique: true
    t.check_constraint "revision > 0", name: "user_phone_contacts_revision_check"
    t.check_constraint "sms_consent_at IS NULL AND sms_consent_revision IS NULL OR sms_consent_at IS NOT NULL AND verified_at IS NOT NULL AND sms_consent_revision IS NOT NULL AND sms_consent_revision = revision", name: "user_phone_contacts_consent_check"
  end

  create_table "users", force: :cascade do |t|
    t.string "email_address", null: false
    t.string "password_digest", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "email_verified_at"
    t.datetime "unverified_account_expires_at"
    t.string "email_verification_token_digest"
    t.datetime "email_verification_token_expires_at"
    t.string "pending_email_address"
    t.string "secondary_email_address"
    t.datetime "secondary_email_verified_at"
    t.string "pending_secondary_email_address"
    t.string "secondary_email_token_digest"
    t.datetime "secondary_email_token_expires_at"
    t.string "email_change_token_digest"
    t.datetime "email_change_token_expires_at"
    t.boolean "service_email_notifications", default: true, null: false
    t.boolean "promotional_emails_enabled", default: false, null: false
    t.datetime "promotional_consent_at"
    t.boolean "platform_admin", default: false, null: false
    t.string "webauthn_user_handle"
    t.datetime "account_closed_at"
    t.boolean "seller", default: false, null: false
    t.datetime "moderation_suspended_at"
    t.bigint "moderation_decision_id"
    t.bigint "account_mail_password_reset_generation", default: 0, null: false
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
    t.index ["email_change_token_digest"], name: "index_users_on_email_change_token_digest", unique: true, where: "(email_change_token_digest IS NOT NULL)"
    t.index ["email_verification_token_digest"], name: "index_users_on_email_verification_token_digest", unique: true, where: "(email_verification_token_digest IS NOT NULL)"
    t.index ["moderation_decision_id"], name: "index_users_on_moderation_decision_id"
    t.index ["pending_email_address"], name: "index_users_on_pending_email_address", unique: true, where: "(pending_email_address IS NOT NULL)"
    t.index ["platform_admin"], name: "index_users_on_platform_admin", unique: true, where: "(platform_admin = true)"
    t.index ["secondary_email_token_digest"], name: "index_users_on_secondary_email_token_digest", unique: true, where: "(secondary_email_token_digest IS NOT NULL)"
    t.index ["seller"], name: "index_users_on_seller"
    t.index ["unverified_account_expires_at"], name: "index_users_on_unverified_account_expires_at"
    t.index ["webauthn_user_handle"], name: "index_users_on_webauthn_user_handle", unique: true, where: "(webauthn_user_handle IS NOT NULL)"
    t.check_constraint "account_mail_password_reset_generation >= 0", name: "users_account_mail_password_reset_generation_non_negative"
  end

  create_table "webauthn_credentials", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "credential_id", null: false
    t.text "public_key", null: false
    t.bigint "sign_count", default: 0, null: false
    t.jsonb "transports", default: [], null: false
    t.string "name", null: false
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["credential_id"], name: "index_webauthn_credentials_on_credential_id", unique: true
    t.index ["user_id", "created_at"], name: "index_webauthn_credentials_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_webauthn_credentials_on_user_id"
  end

  create_table "weekly_offer_events", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "weekly_offer_id", null: false
    t.bigint "actor_id", null: false
    t.bigint "session_id", null: false
    t.string "action", null: false
    t.datetime "occurred_at", null: false
    t.string "idempotency_key", null: false
    t.jsonb "event_data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_weekly_offer_events_on_actor_id"
    t.index ["id", "shop_id"], name: "index_weekly_offer_events_on_id_and_shop_id", unique: true
    t.index ["session_id"], name: "index_weekly_offer_events_on_session_id"
    t.index ["shop_id"], name: "index_weekly_offer_events_on_shop_id"
    t.index ["weekly_offer_id", "idempotency_key"], name: "index_weekly_offer_events_on_offer_key", unique: true
    t.index ["weekly_offer_id", "occurred_at", "id"], name: "index_weekly_offer_events_on_offer_time_id"
  end

  create_table "weekly_offer_items", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "weekly_offer_id", null: false
    t.bigint "product_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["id", "shop_id"], name: "index_weekly_offer_items_on_id_and_shop_id", unique: true
    t.index ["product_id", "shop_id"], name: "index_weekly_offer_items_on_product_id_and_shop_id"
    t.index ["shop_id"], name: "index_weekly_offer_items_on_shop_id"
    t.index ["weekly_offer_id", "product_id"], name: "index_weekly_offer_items_on_weekly_offer_id_and_product_id", unique: true
  end

  create_table "weekly_offer_targets", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "weekly_offer_id", null: false
    t.bigint "group_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["group_id", "shop_id", "weekly_offer_id"], name: "idx_on_group_id_shop_id_weekly_offer_id_90103fc487"
    t.index ["id", "shop_id"], name: "index_weekly_offer_targets_on_id_and_shop_id", unique: true
    t.index ["shop_id"], name: "index_weekly_offer_targets_on_shop_id"
    t.index ["weekly_offer_id", "group_id", "shop_id"], name: "index_weekly_offer_targets_on_offer_group_shop", unique: true
    t.index ["weekly_offer_id", "group_id"], name: "index_weekly_offer_targets_on_weekly_offer_id_and_group_id", unique: true
  end

  create_table "weekly_offers", force: :cascade do |t|
    t.bigint "shop_id", null: false
    t.bigint "created_by_id", null: false
    t.string "title", null: false
    t.text "body", null: false
    t.date "week_starts_on", null: false
    t.datetime "orders_close_at", null: false
    t.string "status", default: "draft", null: false
    t.integer "revision", default: 0, null: false
    t.datetime "published_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_weekly_offers_on_created_by_id"
    t.index ["id", "shop_id"], name: "index_weekly_offers_on_id_and_shop_id", unique: true
    t.index ["shop_id", "status", "week_starts_on"], name: "index_weekly_offers_on_shop_id_and_status_and_week_starts_on"
    t.index ["shop_id"], name: "index_weekly_offers_on_shop_id"
    t.check_constraint "(status::text = 'draft'::text) = (published_at IS NULL)", name: "weekly_offers_publication_check"
    t.check_constraint "revision >= 0", name: "weekly_offers_revision_check"
    t.check_constraint "status::text = ANY (ARRAY['draft'::character varying::text, 'published'::character varying::text, 'closed'::character varying::text])", name: "weekly_offers_status_check"
  end

  add_foreign_key "account_email_deliveries", "users"
  add_foreign_key "account_mail_deliveries", "users"
  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "admin_support_realtime_grants", "conversations", on_delete: :cascade
  add_foreign_key "admin_support_realtime_grants", "sessions", on_delete: :cascade
  add_foreign_key "billing_accounting_period_events", "billing_accounting_periods", column: ["billing_accounting_period_id", "shop_id"], primary_key: ["id", "shop_id"], name: "billing_period_event_fk"
  add_foreign_key "billing_accounting_period_events", "shops"
  add_foreign_key "billing_accounting_period_events", "users", column: "actor_id"
  add_foreign_key "billing_accounting_periods", "billing_issuers", column: ["billing_issuer_id", "shop_id"], primary_key: ["id", "shop_id"], name: "billing_period_issuer_fk"
  add_foreign_key "billing_accounting_periods", "shops"
  add_foreign_key "billing_accounting_periods", "users", column: "confirmed_by_id"
  add_foreign_key "billing_credit_fees", "billing_documents", column: ["billing_document_id", "shop_id", "original_invoice_id", "document_kind"], primary_key: ["id", "shop_id", "original_invoice_id", "kind"], name: "fk_billing_credit_fee_document"
  add_foreign_key "billing_credit_fees", "billing_invoice_fees", column: ["billing_invoice_fee_id", "shop_id", "original_invoice_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_credit_fee_original"
  add_foreign_key "billing_credit_fees", "shops"
  add_foreign_key "billing_credit_lines", "billing_documents", column: ["billing_document_id", "shop_id", "original_invoice_id", "document_kind"], primary_key: ["id", "shop_id", "original_invoice_id", "kind"], name: "fk_billing_credit_line_document"
  add_foreign_key "billing_credit_lines", "billing_invoice_lines", column: ["billing_invoice_line_id", "shop_id", "original_invoice_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_credit_line_original"
  add_foreign_key "billing_credit_lines", "shops"
  add_foreign_key "billing_delivery_observations", "billing_email_deliveries", column: ["billing_email_delivery_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_observations_delivery"
  add_foreign_key "billing_delivery_observations", "shops"
  add_foreign_key "billing_delivery_reconciliations", "billing_email_delivery_events", column: ["billing_email_delivery_event_id", "shop_id", "billing_email_delivery_id"], primary_key: ["id", "shop_id", "billing_email_delivery_id"], name: "fk_billing_reconciliation_event"
  add_foreign_key "billing_delivery_reconciliations", "billing_incidents", column: ["billing_incident_id", "shop_id", "billing_email_delivery_id"], primary_key: ["id", "shop_id", "billing_email_delivery_id"], name: "fk_billing_reconciliation_incident"
  add_foreign_key "billing_delivery_reconciliations", "shops"
  add_foreign_key "billing_delivery_reconciliations", "users", column: "actor_id"
  add_foreign_key "billing_document_deliveries", "billing_documents", column: ["billing_document_id", "shop_id", "document_kind"], primary_key: ["id", "shop_id", "kind"], name: "fk_billing_delivery_document"
  add_foreign_key "billing_document_deliveries", "delivery_notes", column: ["delivery_note_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_delivery_note"
  add_foreign_key "billing_document_deliveries", "shops"
  add_foreign_key "billing_document_files", "billing_documents", column: ["billing_document_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "billing_document_files", "shops"
  add_foreign_key "billing_documents", "billing_documents", column: ["original_invoice_id", "shop_id", "original_kind"], primary_key: ["id", "shop_id", "kind"], name: "fk_billing_document_original"
  add_foreign_key "billing_documents", "billing_issuer_shops", column: ["shop_id", "billing_issuer_id"], primary_key: ["shop_id", "billing_issuer_id"], name: "fk_billing_document_issuer_shop"
  add_foreign_key "billing_documents", "billing_issuers"
  add_foreign_key "billing_documents", "invoice_draft_versions", column: ["invoice_draft_version_id", "shop_id", "invoice_draft_id"], primary_key: ["id", "shop_id", "invoice_draft_id"], name: "fk_billing_document_version"
  add_foreign_key "billing_documents", "invoice_drafts", column: ["invoice_draft_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_document_draft"
  add_foreign_key "billing_documents", "shops"
  add_foreign_key "billing_eligibility_decisions", "billing_eligibility_reviews", column: ["billing_eligibility_review_id", "shop_id", "billing_incident_id"], primary_key: ["id", "shop_id", "billing_incident_id"], name: "fk_billing_decision_review"
  add_foreign_key "billing_eligibility_decisions", "shops"
  add_foreign_key "billing_eligibility_decisions", "users", column: "actor_id"
  add_foreign_key "billing_eligibility_reviews", "billing_incidents", column: ["billing_incident_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_eligibility_review_incident"
  add_foreign_key "billing_eligibility_reviews", "shops"
  add_foreign_key "billing_eligibility_reviews", "users", column: "actor_id"
  add_foreign_key "billing_email_channel_evaluations", "billing_documents", column: ["billing_document_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_email_channel_evaluation_document"
  add_foreign_key "billing_email_channel_evaluations", "billing_email_consent_events", column: ["billing_email_consent_event_id", "shop_id", "professional_customer_id", "professional_contact_id", "recipient_digest"], primary_key: ["id", "shop_id", "professional_customer_id", "professional_contact_id", "recipient_digest"], name: "fk_billing_email_channel_evaluation_consent"
  add_foreign_key "billing_email_channel_evaluations", "billing_email_deliveries", name: "fk_billing_email_channel_evaluation_delivery"
  add_foreign_key "billing_email_channel_evaluations", "professional_contacts", column: ["professional_contact_id", "shop_id", "professional_customer_id"], primary_key: ["id", "shop_id", "professional_customer_id"], name: "fk_billing_email_channel_evaluation_contact"
  add_foreign_key "billing_email_channel_evaluations", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_email_channel_evaluation_customer"
  add_foreign_key "billing_email_channel_evaluations", "shops"
  add_foreign_key "billing_email_consent_events", "professional_contacts", column: ["professional_contact_id", "shop_id", "professional_customer_id"], primary_key: ["id", "shop_id", "professional_customer_id"], name: "fk_billing_email_consent_contact"
  add_foreign_key "billing_email_consent_events", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_email_consent_customer"
  add_foreign_key "billing_email_consent_events", "shops"
  add_foreign_key "billing_email_consent_events", "users", column: "evidence_verified_by_id", name: "fk_billing_email_consent_verifier"
  add_foreign_key "billing_email_consent_events", "users", column: "recorded_by_id"
  add_foreign_key "billing_email_deliveries", "billing_document_files", column: ["billing_document_file_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_email_delivery_file"
  add_foreign_key "billing_email_deliveries", "billing_documents", column: ["billing_document_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_email_delivery_document"
  add_foreign_key "billing_email_deliveries", "professional_contacts", column: ["professional_contact_id", "shop_id", "professional_customer_id"], primary_key: ["id", "shop_id", "professional_customer_id"], name: "fk_billing_email_delivery_contact"
  add_foreign_key "billing_email_deliveries", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_email_delivery_customer"
  add_foreign_key "billing_email_deliveries", "sessions", column: "request_session_id", on_delete: :nullify
  add_foreign_key "billing_email_deliveries", "shops"
  add_foreign_key "billing_email_deliveries", "users", column: "actor_id"
  add_foreign_key "billing_email_delivery_events", "billing_email_deliveries", column: ["billing_email_delivery_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_email_event_delivery"
  add_foreign_key "billing_email_delivery_events", "shops"
  add_foreign_key "billing_execution_authorizations", "billing_email_deliveries", column: ["billing_email_delivery_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_execution_delivery"
  add_foreign_key "billing_execution_authorizations", "billing_email_deliveries", column: ["predecessor_delivery_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_execution_predecessor"
  add_foreign_key "billing_execution_authorizations", "shops"
  add_foreign_key "billing_local_simulations", "billing_execution_authorizations", column: ["billing_execution_authorization_id", "shop_id", "billing_document_id", "billing_email_delivery_id"], primary_key: ["id", "shop_id", "billing_document_id", "billing_email_delivery_id"], name: "fk_billing_local_simulation_authorization"
  add_foreign_key "billing_local_simulations", "shops"
  add_foreign_key "billing_execution_eligibility_evidences", "billing_eligibility_decisions", column: ["billing_eligibility_decision_id", "shop_id", "billing_incident_id"], primary_key: ["id", "shop_id", "billing_incident_id"], name: "fk_billing_execution_eligibility_decision"
  add_foreign_key "billing_execution_eligibility_evidences", "billing_email_deliveries", column: ["billing_email_delivery_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_execution_eligibility_delivery"
  add_foreign_key "billing_execution_eligibility_evidences", "billing_execution_authorizations", column: ["billing_execution_authorization_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_execution_eligibility_auth"
  add_foreign_key "billing_execution_eligibility_evidences", "billing_incidents", column: ["billing_incident_id", "shop_id", "billing_email_delivery_id"], primary_key: ["id", "shop_id", "billing_email_delivery_id"], name: "fk_billing_execution_eligibility_incident"
  add_foreign_key "billing_execution_eligibility_evidences", "shops"
  add_foreign_key "billing_execution_evidences", "billing_delivery_reconciliations", column: ["billing_delivery_reconciliation_id", "shop_id", "billing_email_delivery_id"], primary_key: ["id", "shop_id", "billing_email_delivery_id"], name: "fk_billing_execution_evidence_decision"
  add_foreign_key "billing_execution_evidences", "billing_email_deliveries", column: ["billing_email_delivery_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_execution_evidence_delivery"
  add_foreign_key "billing_execution_evidences", "billing_execution_authorizations", column: ["billing_execution_authorization_id", "shop_id", "billing_document_id"], primary_key: ["id", "shop_id", "billing_document_id"], name: "fk_billing_execution_evidence_authorization"
  add_foreign_key "billing_execution_evidences", "shops"
  add_foreign_key "billing_incidents", "billing_email_deliveries", column: ["billing_email_delivery_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_billing_incidents_delivery"
  add_foreign_key "billing_incidents", "billing_issuer_shops", column: ["shop_id", "billing_issuer_id"], primary_key: ["shop_id", "billing_issuer_id"], name: "fk_billing_incidents_issuer"
  add_foreign_key "billing_incidents", "shops"
  add_foreign_key "billing_incidents", "users", column: "resolved_by_id"
  add_foreign_key "billing_invoice_fees", "billing_document_deliveries", column: ["billing_document_id", "shop_id", "delivery_note_id"], primary_key: ["billing_document_id", "shop_id", "delivery_note_id"], name: "fk_billing_invoice_fee_delivery"
  add_foreign_key "billing_invoice_fees", "shops"
  add_foreign_key "billing_invoice_fees", "users", column: "actor_id"
  add_foreign_key "billing_invoice_lines", "billing_document_deliveries", column: ["billing_document_id", "shop_id", "delivery_note_id"], primary_key: ["billing_document_id", "shop_id", "delivery_note_id"], name: "fk_billing_invoice_line_delivery"
  add_foreign_key "billing_invoice_lines", "shops"
  add_foreign_key "billing_issuer_shops", "billing_issuers"
  add_foreign_key "billing_issuer_shops", "shops"
  add_foreign_key "billing_issuers", "shops"
  add_foreign_key "cart_items", "carts", column: ["cart_id", "shop_id"], primary_key: ["id", "shop_id"], on_delete: :cascade
  add_foreign_key "cart_items", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "cart_items", "shops"
  add_foreign_key "carts", "group_deliveries", column: ["group_delivery_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "carts", "professional_contacts", column: ["billing_contact_id", "shop_id", "professional_customer_id"], primary_key: ["id", "shop_id", "professional_customer_id"]
  add_foreign_key "carts", "professional_contacts", column: ["delivery_contact_id", "shop_id", "professional_customer_id"], primary_key: ["id", "shop_id", "professional_customer_id"]
  add_foreign_key "carts", "professional_contacts", column: ["ordering_contact_id", "shop_id", "professional_customer_id"], primary_key: ["id", "shop_id", "professional_customer_id"]
  add_foreign_key "carts", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "carts", "shops"
  add_foreign_key "carts", "users"
  add_foreign_key "communication_delivery_pauses", "communications"
  add_foreign_key "communication_delivery_pauses", "communications", column: ["communication_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_communication_delivery_pause_shop"
  add_foreign_key "communication_delivery_pauses", "shops"
  add_foreign_key "communication_delivery_pauses", "users", column: "paused_by_id"
  add_foreign_key "communication_delivery_pauses", "users", column: "resumed_by_id"
  add_foreign_key "communication_delivery_reconciliation_events", "communication_recipients"
  add_foreign_key "communication_delivery_reconciliation_events", "communication_recipients", column: ["communication_recipient_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_communication_delivery_reconciliation_recipient_shop"
  add_foreign_key "communication_delivery_reconciliation_events", "shops"
  add_foreign_key "communication_delivery_reconciliation_events", "users", column: "actor_id"
  add_foreign_key "communication_moderation_events", "conversations", column: "review_conversation_id", on_delete: :nullify
  add_foreign_key "communication_moderation_events", "groups"
  add_foreign_key "communication_moderation_events", "message_reports"
  add_foreign_key "communication_moderation_events", "messages"
  add_foreign_key "communication_moderation_events", "users", column: "actor_id"
  add_foreign_key "communication_moderation_events", "users", column: "subject_user_id"
  add_foreign_key "communication_recipient_groups", "communication_recipients"
  add_foreign_key "communication_recipient_groups", "communication_recipients", column: ["communication_recipient_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "communication_recipient_groups", "groups"
  add_foreign_key "communication_recipient_groups", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "communication_recipients", "communications"
  add_foreign_key "communication_recipients", "communications", column: ["communication_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "communication_recipients", "users"
  add_foreign_key "communication_targets", "communications"
  add_foreign_key "communication_targets", "communications", column: ["communication_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "communication_targets", "groups"
  add_foreign_key "communication_targets", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "communication_targets", "users"
  add_foreign_key "communications", "shops"
  add_foreign_key "communications", "shops", column: "target_shop_id"
  add_foreign_key "communications", "users", column: "author_id"
  add_foreign_key "communications", "weekly_offers"
  add_foreign_key "communications", "weekly_offers", column: ["weekly_offer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "conversation_participants", "conversations"
  add_foreign_key "conversation_participants", "users"
  add_foreign_key "conversations", "groups"
  add_foreign_key "conversations", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "conversations", "orders"
  add_foreign_key "conversations", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "conversations", "shops"
  add_foreign_key "conversations", "users", column: "created_by_id"
  add_foreign_key "delivery_note_buyer_attributions", "billing_document_deliveries", column: ["shop_id", "delivery_note_id"], primary_key: ["shop_id", "delivery_note_id"], name: "delivery_note_buyer_billed_fk"
  add_foreign_key "delivery_note_buyer_attributions", "delivery_notes", column: ["delivery_note_id", "shop_id"], primary_key: ["id", "shop_id"], name: "delivery_note_buyer_note_fk"
  add_foreign_key "delivery_note_buyer_attributions", "shops"
  add_foreign_key "delivery_note_buyer_attributions", "users"
  add_foreign_key "delivery_notes", "order_events", column: ["order_event_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"]
  add_foreign_key "delivery_notes", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "delivery_notes", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "delivery_notes", "shops"
  add_foreign_key "fulfillment_configuration_events", "shops"
  add_foreign_key "fulfillment_points", "shops"
  add_foreign_key "fulfillment_slots", "fulfillment_points", column: ["fulfillment_point_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "fulfillment_slots", "shops"
  add_foreign_key "group_consents", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_consents", "shops"
  add_foreign_key "group_consents", "users", column: "recorded_by_id"
  add_foreign_key "group_deliveries", "group_delivery_versions", column: ["current_version_id", "shop_id", "id"], primary_key: ["id", "shop_id", "group_delivery_id"], name: "group_deliveries_current_version"
  add_foreign_key "group_deliveries", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_deliveries", "shops"
  add_foreign_key "group_deliveries", "weekly_offer_targets", column: ["weekly_offer_id", "group_id", "shop_id"], primary_key: ["weekly_offer_id", "group_id", "shop_id"]
  add_foreign_key "group_delivery_proposals", "fulfillment_slots", column: ["target_slot_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_delivery_proposals", "group_deliveries", column: ["group_delivery_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_delivery_proposals", "group_delivery_versions", column: ["source_version_id", "shop_id", "group_delivery_id"], primary_key: ["id", "shop_id", "group_delivery_id"], name: "group_delivery_proposal_source"
  add_foreign_key "group_delivery_proposals", "group_events", column: "place_choice_event_id"
  add_foreign_key "group_delivery_proposals", "shops"
  add_foreign_key "group_delivery_proposals", "users", column: "proposed_by_id", on_delete: :nullify
  add_foreign_key "group_delivery_responses", "group_delivery_proposals", column: ["group_delivery_proposal_id", "shop_id", "group_delivery_id"], primary_key: ["id", "shop_id", "group_delivery_id"], name: "group_delivery_response_proposal"
  add_foreign_key "group_delivery_responses", "orders", column: ["order_id", "shop_id", "group_delivery_id"], primary_key: ["id", "shop_id", "group_delivery_id"], name: "group_delivery_response_order"
  add_foreign_key "group_delivery_responses", "shops"
  add_foreign_key "group_delivery_responses", "users", column: "buyer_id", on_delete: :nullify
  add_foreign_key "group_delivery_versions", "fulfillment_slots", column: ["fulfillment_slot_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_delivery_versions", "group_deliveries", column: ["group_delivery_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_delivery_versions", "group_delivery_proposals", column: ["group_delivery_proposal_id", "shop_id", "group_delivery_id"], primary_key: ["id", "shop_id", "group_delivery_id"], name: "group_delivery_version_proposal"
  add_foreign_key "group_delivery_versions", "shops"
  add_foreign_key "group_delivery_versions", "users", column: "confirmed_by_id", on_delete: :nullify
  add_foreign_key "group_events", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_events", "shops"
  add_foreign_key "group_events", "users", column: "actor_id"
  add_foreign_key "group_invitations", "group_consents", column: ["group_consent_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_invitations", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_invitations", "shops"
  add_foreign_key "group_invitations", "users", column: "invited_by_id"
  add_foreign_key "group_memberships", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_memberships", "shops"
  add_foreign_key "group_memberships", "users"
  add_foreign_key "group_notifications", "group_events", column: ["group_event_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_notifications", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_notifications", "shops"
  add_foreign_key "group_notifications", "users", column: "recipient_id"
  add_foreign_key "group_requests", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "group_requests", "shops"
  add_foreign_key "group_requests", "users", column: "decided_by_id"
  add_foreign_key "group_requests", "users", column: "requested_by_id"
  add_foreign_key "groups", "fulfillment_points", column: ["fulfillment_point_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "groups", "shops"
  add_foreign_key "invoice_draft_deliveries", "delivery_notes", column: ["delivery_note_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "invoice_draft_deliveries", "invoice_drafts", column: ["invoice_draft_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "invoice_draft_deliveries", "shops"
  add_foreign_key "invoice_draft_events", "invoice_draft_versions", column: ["invoice_draft_version_id", "shop_id", "invoice_draft_id"], primary_key: ["id", "shop_id", "invoice_draft_id"]
  add_foreign_key "invoice_draft_events", "invoice_drafts", column: ["invoice_draft_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "invoice_draft_events", "shops"
  add_foreign_key "invoice_draft_events", "users", column: "actor_id"
  add_foreign_key "invoice_draft_versions", "invoice_drafts", column: ["invoice_draft_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "invoice_draft_versions", "shops"
  add_foreign_key "invoice_drafts", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "invoice_drafts", "shops"
  add_foreign_key "message_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "message_attachments", "messages"
  add_foreign_key "message_notifications", "messages", on_delete: :cascade
  add_foreign_key "message_notifications", "users", column: "recipient_id"
  add_foreign_key "message_reports", "messages"
  add_foreign_key "message_reports", "users", column: "reported_by_id"
  add_foreign_key "messages", "conversations"
  add_foreign_key "messages", "orders"
  add_foreign_key "messages", "users", column: "author_id"
  add_foreign_key "messages", "weekly_offers"
  add_foreign_key "mfa_recovery_codes", "users"
  add_foreign_key "moderation_notices", "communication_moderation_events"
  add_foreign_key "moderation_notices", "users", column: "recipient_id"
  add_foreign_key "moderation_review_requests", "communication_moderation_events"
  add_foreign_key "moderation_review_requests", "conversations"
  add_foreign_key "moderation_review_requests", "users", column: "requested_by_id"
  add_foreign_key "notification_email_reconciliation_events", "group_notifications", on_delete: :nullify
  add_foreign_key "notification_email_reconciliation_events", "message_notifications", on_delete: :nullify
  add_foreign_key "notification_email_reconciliation_events", "moderation_notices", on_delete: :nullify
  add_foreign_key "notification_email_reconciliation_events", "order_notifications", on_delete: :nullify
  add_foreign_key "notification_email_reconciliation_events", "service_notification_events", on_delete: :nullify
  add_foreign_key "notification_email_reconciliation_events", "shops", on_delete: :nullify
  add_foreign_key "notification_email_reconciliation_events", "users", column: "actor_id"
  add_foreign_key "notification_preference_events", "notification_preferences"
  add_foreign_key "notification_preference_events", "notification_preferences", column: ["notification_preference_id", "user_id"], primary_key: ["id", "user_id"]
  add_foreign_key "notification_preference_events", "users"
  add_foreign_key "notification_preference_events", "users", column: "actor_id"
  add_foreign_key "notification_preferences", "users"
  add_foreign_key "order_cancellation_requests", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_cancellation_requests", "shops"
  add_foreign_key "order_cancellation_requests", "users", column: "requested_by_id"
  add_foreign_key "order_events", "order_cancellation_requests", column: ["order_cancellation_request_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"], name: "fk_order_events_cancellation_identity"
  add_foreign_key "order_events", "order_fulfillment_proposals", column: ["order_fulfillment_proposal_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"], name: "fk_order_events_fulfillment_proposal"
  add_foreign_key "order_events", "order_price_proposals", column: ["order_price_proposal_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"], name: "fk_order_events_price_proposal_identity"
  add_foreign_key "order_events", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_events", "shops"
  add_foreign_key "order_events", "users", column: "actor_id"
  add_foreign_key "order_fulfillment_proposals", "fulfillment_slots", column: ["source_slot_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_fulfillment_proposals", "fulfillment_slots", column: ["target_slot_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_fulfillment_proposals", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_fulfillment_proposals", "shops"
  add_foreign_key "order_items", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_items", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_items", "shops"
  add_foreign_key "order_items", "stock_reservations", column: ["stock_reservation_id", "shop_id", "product_id"], primary_key: ["id", "shop_id", "product_id"]
  add_foreign_key "order_notifications", "order_events", column: ["order_event_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"], name: "fk_order_notifications_event_identity", on_delete: :cascade
  add_foreign_key "order_notifications", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_notifications", "shops"
  add_foreign_key "order_notifications", "users", column: "recipient_id"
  add_foreign_key "order_payment_records", "order_events", column: ["order_event_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"], name: "fk_order_payment_records_event_identity"
  add_foreign_key "order_payment_records", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_payment_records", "shops"
  add_foreign_key "order_payment_records", "users", column: "actor_id"
  add_foreign_key "order_price_proposals", "order_items", column: ["order_item_id", "shop_id", "order_id"], primary_key: ["id", "shop_id", "order_id"], name: "fk_order_price_proposals_item_identity"
  add_foreign_key "order_price_proposals", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "order_price_proposals", "shops"
  add_foreign_key "orders", "fulfillment_slots", column: ["fulfillment_slot_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "orders", "group_deliveries", column: ["group_delivery_id", "shop_id", "group_id", "weekly_offer_id"], primary_key: ["id", "shop_id", "group_id", "weekly_offer_id"], name: "orders_group_context"
  add_foreign_key "orders", "group_delivery_versions", column: ["group_delivery_version_id", "shop_id", "group_delivery_id"], primary_key: ["id", "shop_id", "group_delivery_id"], name: "orders_group_delivery_version"
  add_foreign_key "orders", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "orders", "shops"
  add_foreign_key "orders", "users"
  add_foreign_key "personal_notifications", "communication_moderation_events", column: "moderation_event_id", on_delete: :cascade
  add_foreign_key "personal_notifications", "communication_recipients", on_delete: :cascade
  add_foreign_key "personal_notifications", "group_notifications", on_delete: :cascade
  add_foreign_key "personal_notifications", "message_notifications", on_delete: :cascade
  add_foreign_key "personal_notifications", "order_notifications", on_delete: :cascade
  add_foreign_key "personal_notifications", "security_events", on_delete: :cascade
  add_foreign_key "personal_notifications", "service_notification_events", on_delete: :cascade
  add_foreign_key "personal_notifications", "users", on_delete: :cascade
  add_foreign_key "platform_admin_access_logs", "users", column: "actor_id"
  add_foreign_key "platform_export_attempts", "platform_export_authorizations", column: ["platform_export_authorization_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "platform_export_attempts", "shops"
  add_foreign_key "platform_export_attempts", "users", column: "resolved_by_id", on_delete: :nullify
  add_foreign_key "platform_export_authorization_events", "platform_export_attempts", column: ["platform_export_attempt_id", "attempt_authorization_id", "attempt_shop_id"], primary_key: ["id", "platform_export_authorization_id", "shop_id"], on_delete: :nullify
  add_foreign_key "platform_export_authorization_events", "platform_export_authorizations", column: ["platform_export_authorization_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "platform_export_authorization_events", "shops"
  add_foreign_key "platform_export_authorization_events", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "platform_export_authorization_items", "delivery_notes", column: ["delivery_note_id", "source_shop_id"], primary_key: ["id", "shop_id"], on_delete: :nullify
  add_foreign_key "platform_export_authorization_items", "invoice_draft_versions", column: ["invoice_draft_version_id", "source_shop_id", "invoice_draft_id"], primary_key: ["id", "shop_id", "invoice_draft_id"], on_delete: :nullify
  add_foreign_key "platform_export_authorization_items", "orders", column: ["order_id", "source_shop_id"], primary_key: ["id", "shop_id"], on_delete: :nullify
  add_foreign_key "platform_export_authorization_items", "platform_export_authorizations", column: ["platform_export_authorization_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "platform_export_authorization_items", "shops"
  add_foreign_key "platform_export_authorizations", "platform_export_authorizations", column: ["previous_authorization_id", "previous_shop_id"], primary_key: ["id", "shop_id"], on_delete: :nullify
  add_foreign_key "platform_export_authorizations", "shops"
  add_foreign_key "platform_export_authorizations", "users", column: "decided_by_id", on_delete: :nullify
  add_foreign_key "platform_export_authorizations", "users", column: "requested_by_id", on_delete: :nullify
  add_foreign_key "platform_export_authorizations", "users", column: "revoked_by_id", on_delete: :nullify
  add_foreign_key "product_category_events", "product_categories", on_delete: :restrict
  add_foreign_key "product_category_events", "users", column: "actor_id", on_delete: :restrict
  add_foreign_key "product_code_corrections", "product_code_reservations", column: ["shop_id", "product_id", "new_code"], primary_key: ["shop_id", "product_id", "code"], name: "fk_code_corrections_new_reservation", on_delete: :restrict
  add_foreign_key "product_code_corrections", "product_code_reservations", column: ["shop_id", "product_id", "previous_code"], primary_key: ["shop_id", "product_id", "code"], name: "fk_code_corrections_previous_reservation", on_delete: :restrict
  add_foreign_key "product_code_corrections", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_code_corrections_product_shop", on_delete: :restrict
  add_foreign_key "product_code_corrections", "shops", on_delete: :restrict
  add_foreign_key "product_code_corrections", "users", column: "actor_id", on_delete: :restrict
  add_foreign_key "product_code_reservations", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_code_reservations_product_shop", on_delete: :restrict
  add_foreign_key "product_code_reservations", "shops", on_delete: :restrict
  add_foreign_key "product_favorites", "products"
  add_foreign_key "product_favorites", "shops"
  add_foreign_key "product_favorites", "users"
  add_foreign_key "product_import_previews", "sessions", on_delete: :cascade
  add_foreign_key "product_import_previews", "shops"
  add_foreign_key "product_import_previews", "users"
  add_foreign_key "product_inventories", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "product_inventories", "shops"
  add_foreign_key "product_moderation_events", "products"
  add_foreign_key "product_moderation_events", "shops"
  add_foreign_key "product_moderation_events", "users", column: "actor_id"
  add_foreign_key "product_moderation_resolutions", "product_moderation_events"
  add_foreign_key "product_moderation_resolutions", "product_moderation_reviews"
  add_foreign_key "product_moderation_resolutions", "products"
  add_foreign_key "product_moderation_resolutions", "shops"
  add_foreign_key "product_moderation_resolutions", "users", column: "actor_id"
  add_foreign_key "product_moderation_review_events", "product_moderation_reviews"
  add_foreign_key "product_moderation_review_events", "shops"
  add_foreign_key "product_moderation_review_events", "users", column: "actor_id"
  add_foreign_key "product_moderation_reviews", "product_moderation_events"
  add_foreign_key "product_moderation_reviews", "products"
  add_foreign_key "product_moderation_reviews", "shops"
  add_foreign_key "product_moderation_reviews", "users", column: "seller_id"
  add_foreign_key "product_price_rules", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "product_price_rules", "shops"
  add_foreign_key "product_price_rules", "users", column: "created_by_id"
  add_foreign_key "product_reports", "products"
  add_foreign_key "product_reports", "shops"
  add_foreign_key "product_reports", "users", column: "reporter_id"
  add_foreign_key "product_review_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "product_review_attachments", "product_moderation_reviews"
  add_foreign_key "product_review_attachments", "shops"
  add_foreign_key "products", "product_categories", on_delete: :restrict
  add_foreign_key "products", "product_code_reservations", column: ["shop_id", "id", "code"], primary_key: ["shop_id", "product_id", "code"], name: "fk_products_current_code_reservation", deferrable: :deferred
  add_foreign_key "products", "shops"
  add_foreign_key "professional_addresses", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "professional_addresses", "shops"
  add_foreign_key "professional_contacts", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "professional_contacts", "shops"
  add_foreign_key "professional_customer_accesses", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "professional_customer_accesses", "shops"
  add_foreign_key "professional_customer_accesses", "users"
  add_foreign_key "professional_customer_events", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "professional_customer_events", "shops"
  add_foreign_key "professional_customer_events", "users", column: "actor_id"
  add_foreign_key "professional_customers", "shops"
  add_foreign_key "retention_holds", "users", column: "placed_by_id"
  add_foreign_key "seller_application_documents", "seller_application_documents", column: "replaces_document_id"
  add_foreign_key "seller_application_documents", "seller_application_versions"
  add_foreign_key "seller_application_documents", "seller_document_requirements"
  add_foreign_key "seller_application_events", "seller_application_versions"
  add_foreign_key "seller_application_events", "seller_applications"
  add_foreign_key "seller_application_events", "users", column: "actor_id"
  add_foreign_key "seller_application_versions", "seller_application_classifications", column: "activity_id"
  add_foreign_key "seller_application_versions", "seller_application_classifications", column: "legal_form_id"
  add_foreign_key "seller_application_versions", "seller_applications"
  add_foreign_key "seller_applications", "users"
  add_foreign_key "seller_document_requirements", "seller_application_classifications", column: "activity_id"
  add_foreign_key "seller_document_requirements", "seller_application_classifications", column: "legal_form_id"
  add_foreign_key "seller_export_outboxes", "seller_export_render_admissions", column: ["seller_export_render_admission_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "seller_export_outboxes", "shops"
  add_foreign_key "seller_export_render_admissions", "seller_export_render_slots"
  add_foreign_key "seller_export_render_admissions", "sessions", on_delete: :nullify
  add_foreign_key "seller_export_render_admissions", "shops"
  add_foreign_key "seller_export_render_admissions", "users"
  add_foreign_key "seller_export_render_claims", "active_storage_blobs", column: "blob_id", on_delete: :nullify
  add_foreign_key "seller_export_render_claims", "seller_export_render_admissions", column: ["seller_export_render_admission_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "seller_export_render_claims", "shops"
  add_foreign_key "seller_indicator_export_events", "shops"
  add_foreign_key "seller_indicator_export_events", "users", column: "actor_id", on_delete: :restrict
  add_foreign_key "seller_order_export_events", "shops"
  add_foreign_key "seller_order_export_events", "users", column: "actor_id", on_delete: :restrict
  add_foreign_key "seller_order_export_items", "orders", column: ["order_id", "shop_id"], primary_key: ["id", "shop_id"], on_delete: :cascade
  add_foreign_key "seller_order_export_items", "seller_order_exports", column: ["seller_order_export_id", "shop_id"], primary_key: ["id", "shop_id"], on_delete: :cascade
  add_foreign_key "seller_order_export_items", "shops"
  add_foreign_key "seller_order_exports", "sessions", on_delete: :nullify
  add_foreign_key "seller_order_exports", "shops"
  add_foreign_key "seller_order_exports", "users"
  add_foreign_key "seller_professional_customer_export_events", "shops"
  add_foreign_key "seller_professional_customer_export_events", "users", column: "actor_id", on_delete: :restrict
  add_foreign_key "seller_professional_customer_export_items", "professional_customers", column: ["professional_customer_id", "shop_id"], primary_key: ["id", "shop_id"], on_delete: :cascade
  add_foreign_key "seller_professional_customer_export_items", "seller_professional_customer_exports", column: ["seller_professional_customer_export_id", "shop_id"], primary_key: ["id", "shop_id"], on_delete: :cascade
  add_foreign_key "seller_professional_customer_export_items", "shops"
  add_foreign_key "seller_professional_customer_exports", "sessions", on_delete: :nullify
  add_foreign_key "seller_professional_customer_exports", "shops"
  add_foreign_key "seller_professional_customer_exports", "users"
  add_foreign_key "service_notification_events", "billing_incidents", column: ["billing_incident_id", "shop_id"], primary_key: ["id", "shop_id"], name: "fk_service_events_billing_incident"
  add_foreign_key "service_notification_events", "product_inventories", on_delete: :cascade
  add_foreign_key "service_notification_events", "users", on_delete: :cascade
  add_foreign_key "sessions", "shops", column: "selected_shop_id", on_delete: :nullify
  add_foreign_key "sessions", "users"
  add_foreign_key "shop_follows", "shops"
  add_foreign_key "shop_follows", "users"
  add_foreign_key "shop_media", "active_storage_blobs", column: "blob_id"
  add_foreign_key "shop_media", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "shop_media", "shops"
  add_foreign_key "shop_posts", "shops"
  add_foreign_key "shop_staff_events", "shop_staff_memberships", column: ["shop_staff_membership_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "shop_staff_events", "shops"
  add_foreign_key "shop_staff_events", "users", column: "actor_id"
  add_foreign_key "shop_staff_events", "users", column: "subject_user_id"
  add_foreign_key "shop_staff_invitations", "shops"
  add_foreign_key "shop_staff_invitations", "users", column: "invited_by_id"
  add_foreign_key "shop_staff_memberships", "shops"
  add_foreign_key "shop_staff_memberships", "users"
  add_foreign_key "shop_staff_memberships", "users", column: "revoked_by_id"
  add_foreign_key "shop_staff_permissions", "shop_staff_memberships", column: ["shop_staff_membership_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "shop_staff_permissions", "shops"
  add_foreign_key "shop_staff_permissions", "users", column: "granted_by_id"
  add_foreign_key "shops", "municipalities"
  add_foreign_key "shops", "seller_applications"
  add_foreign_key "shops", "users"
  add_foreign_key "sms_attempts", "sms_attempts", column: "related_attempt_id"
  add_foreign_key "sms_attempts", "sms_budget_reservations"
  add_foreign_key "sms_attempts", "user_phone_contacts"
  add_foreign_key "sms_attempts", "users"
  add_foreign_key "sms_budget_buckets", "sms_budget_periods"
  add_foreign_key "sms_budget_reservations", "sms_budget_periods"
  add_foreign_key "sms_budget_reservations", "users"
  add_foreign_key "sms_callback_inboxes", "sms_attempts"
  add_foreign_key "sms_delivery_reconciliation_events", "sms_attempts"
  add_foreign_key "sms_delivery_reconciliation_events", "users", column: "actor_id"
  add_foreign_key "stock_movements", "product_inventories", column: ["product_inventory_id", "shop_id", "product_id"], primary_key: ["id", "shop_id", "product_id"]
  add_foreign_key "stock_movements", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "stock_movements", "shops"
  add_foreign_key "stock_movements", "stock_reservations", column: ["stock_reservation_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "stock_movements", "users", column: "actor_id"
  add_foreign_key "stock_reservations", "product_inventories", column: ["product_inventory_id", "shop_id", "product_id"], primary_key: ["id", "shop_id", "product_id"]
  add_foreign_key "stock_reservations", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "stock_reservations", "shops"
  add_foreign_key "stock_reservations", "users", column: "actor_id"
  add_foreign_key "user_phone_contacts", "users"
  add_foreign_key "users", "communication_moderation_events", column: "moderation_decision_id"
  add_foreign_key "webauthn_credentials", "users"
  add_foreign_key "weekly_offer_events", "shops"
  add_foreign_key "weekly_offer_events", "users", column: "actor_id"
  add_foreign_key "weekly_offer_events", "weekly_offers", column: ["weekly_offer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "weekly_offer_items", "products", column: ["product_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "weekly_offer_items", "shops"
  add_foreign_key "weekly_offer_items", "weekly_offers", column: ["weekly_offer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "weekly_offer_targets", "groups", column: ["group_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "weekly_offer_targets", "shops"
  add_foreign_key "weekly_offer_targets", "weekly_offers", column: ["weekly_offer_id", "shop_id"], primary_key: ["id", "shop_id"]
  add_foreign_key "weekly_offers", "shops"
  add_foreign_key "weekly_offers", "users", column: "created_by_id"

  execute "CREATE OR REPLACE FUNCTION public.prevent_billing_record_mutation()\n RETURNS trigger\n LANGUAGE plpgsql\nAS $function$\nBEGIN\n  RAISE EXCEPTION 'billing records are immutable' USING ERRCODE = '55000';\nEND;\n$function$\n"
  execute "CREATE OR REPLACE FUNCTION public.prevent_billing_issuer_identity_change()\n RETURNS trigger\n LANGUAGE plpgsql\nAS $function$\nBEGIN\n  IF NEW.shop_id IS DISTINCT FROM OLD.shop_id OR NEW.legal_reference IS DISTINCT FROM OLD.legal_reference\n    OR NEW.legal_identity IS DISTINCT FROM OLD.legal_identity THEN\n    RAISE EXCEPTION 'billing issuer identity is immutable' USING ERRCODE = '55000';\n  END IF;\n  RETURN NEW;\nEND;\n$function$\n"
  execute "CREATE OR REPLACE FUNCTION public.billing_accounting_period_history()\n RETURNS trigger\n LANGUAGE plpgsql\n SECURITY DEFINER\n SET search_path TO 'pg_catalog', 'public', 'pg_temp'\nAS $function$\nBEGIN\n  IF TG_OP = 'UPDATE' AND\n    (OLD.shop_id, OLD.billing_issuer_id, OLD.starts_on) IS DISTINCT FROM\n    (NEW.shop_id, NEW.billing_issuer_id, NEW.starts_on) THEN\n    RAISE EXCEPTION 'Accounting period identity cannot be changed' USING ERRCODE = '23514';\n  END IF;\n  IF TG_OP = 'UPDATE' AND OLD.closed_on IS NOT NULL AND NEW.closed_on IS NULL THEN\n    RAISE EXCEPTION 'Verified closure cannot be cleared' USING ERRCODE = '23514';\n  END IF;\n  IF NEW.closed_on IS NOT NULL AND (TG_OP = 'INSERT' OR\n    (OLD.closed_on, OLD.confirmed_at, OLD.confirmed_by_id, OLD.evidence_reference, OLD.change_reason)\n    IS DISTINCT FROM\n    (NEW.closed_on, NEW.confirmed_at, NEW.confirmed_by_id, NEW.evidence_reference, NEW.change_reason)) THEN\n    INSERT INTO public.billing_accounting_period_events\n      (shop_id, billing_accounting_period_id, actor_id, action, previous_closed_on,\n       closed_on, reason, evidence_reference, created_at, updated_at)\n    VALUES\n      (NEW.shop_id, NEW.id, NEW.confirmed_by_id, CASE WHEN TG_OP = 'INSERT' OR OLD.closed_on IS NULL\n        THEN 'close' ELSE 'correct' END, CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE OLD.closed_on END,\n       NEW.closed_on, NEW.change_reason, NEW.evidence_reference, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP);\n  END IF;\n  RETURN NEW;\nEND;\n$function$\n"
  execute "CREATE OR REPLACE FUNCTION public.guard_delivery_note_buyer_attribution()\n RETURNS trigger\n LANGUAGE plpgsql\nAS $function$\nDECLARE source_user_id bigint;\nBEGIN\n  IF TG_OP = 'UPDATE' THEN\n    RAISE EXCEPTION 'Attribution is immutable' USING ERRCODE = '55000';\n  END IF;\n  SELECT o.user_id INTO source_user_id FROM delivery_notes n\n  JOIN orders o ON o.id = n.order_id AND o.shop_id = n.shop_id\n  WHERE n.id = NEW.delivery_note_id AND n.shop_id = NEW.shop_id FOR SHARE OF o;\n  IF source_user_id IS NULL OR source_user_id <> NEW.user_id THEN\n    RAISE EXCEPTION 'Attribution does not match the source buyer' USING ERRCODE = '23514';\n  END IF;\n  RETURN NEW;\nEND;\n$function$\n"
  execute "DO $$\nBEGIN\n  IF NOT EXISTS (\n    SELECT 1 FROM pg_catalog.pg_roles\n    WHERE rolname = 'billing_history_writer' AND NOT rolcanlogin AND NOT rolsuper\n      AND NOT rolcreatedb AND NOT rolcreaterole AND NOT rolinherit\n      AND NOT rolreplication AND NOT rolbypassrls\n  ) THEN\n    RAISE EXCEPTION 'A restricted billing_history_writer role must be provisioned first';\n  END IF;\nEND;\n$$;\n"
  execute "REVOKE INSERT, UPDATE, DELETE ON billing_accounting_period_events FROM PUBLIC"
  execute "REVOKE DELETE ON delivery_note_buyer_attributions FROM PUBLIC"
  execute "GRANT USAGE ON SCHEMA public TO billing_history_writer"
  execute "GRANT INSERT ON billing_accounting_period_events TO billing_history_writer"
  execute "GRANT USAGE, SELECT ON SEQUENCE billing_accounting_period_events_id_seq TO billing_history_writer"
  execute "ALTER FUNCTION billing_accounting_period_history() OWNER TO billing_history_writer"
  execute "CREATE TRIGGER billing_document_files_immutable BEFORE DELETE OR UPDATE ON public.billing_document_files FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_delivery_observations_immutable BEFORE DELETE OR UPDATE ON public.billing_delivery_observations FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_delivery_reconciliations_immutable BEFORE DELETE OR UPDATE ON public.billing_delivery_reconciliations FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_execution_authorizations_immutable BEFORE DELETE OR UPDATE ON public.billing_execution_authorizations FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_execution_eligibility_evidences_immutable BEFORE DELETE OR UPDATE ON public.billing_execution_eligibility_evidences FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_execution_evidences_immutable BEFORE DELETE OR UPDATE ON public.billing_execution_evidences FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_local_simulations_immutable BEFORE DELETE OR UPDATE ON public.billing_local_simulations FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_eligibility_decisions_immutable BEFORE DELETE OR UPDATE ON public.billing_eligibility_decisions FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_eligibility_reviews_immutable BEFORE DELETE OR UPDATE ON public.billing_eligibility_reviews FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_documents_immutable BEFORE DELETE OR UPDATE ON public.billing_documents FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_document_deliveries_immutable BEFORE DELETE OR UPDATE ON public.billing_document_deliveries FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_invoice_lines_immutable BEFORE DELETE OR UPDATE ON public.billing_invoice_lines FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_credit_lines_immutable BEFORE DELETE OR UPDATE ON public.billing_credit_lines FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_invoice_fees_immutable BEFORE DELETE OR UPDATE ON public.billing_invoice_fees FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_credit_fees_immutable BEFORE DELETE OR UPDATE ON public.billing_credit_fees FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_issuer_identity_immutable BEFORE UPDATE ON public.billing_issuers FOR EACH ROW EXECUTE FUNCTION prevent_billing_issuer_identity_change()"
  execute "CREATE TRIGGER billing_accounting_period_history AFTER INSERT OR UPDATE ON public.billing_accounting_periods FOR EACH ROW EXECUTE FUNCTION billing_accounting_period_history()"
  execute "CREATE TRIGGER delivery_note_buyer_attribution_guard BEFORE INSERT OR UPDATE ON public.delivery_note_buyer_attributions FOR EACH ROW EXECUTE FUNCTION guard_delivery_note_buyer_attribution()"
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
  execute "CREATE TRIGGER billing_email_consent_events_immutable BEFORE UPDATE OR DELETE ON public.billing_email_consent_events FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_email_channel_evaluations_immutable BEFORE UPDATE OR DELETE ON public.billing_email_channel_evaluations FOR EACH ROW EXECUTE FUNCTION prevent_billing_record_mutation()"
  execute "CREATE TRIGGER billing_email_channel_evaluation_identity BEFORE INSERT ON public.billing_email_channel_evaluations FOR EACH ROW EXECUTE FUNCTION validate_billing_email_channel_evaluation_identity()"
end

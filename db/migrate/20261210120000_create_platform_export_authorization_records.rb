class CreatePlatformExportAuthorizationRecords < ActiveRecord::Migration[8.1]
  def change
    create_table :platform_export_authorizations do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :requested_by_id
      t.bigint :decided_by_id
      t.bigint :revoked_by_id
      t.bigint :previous_authorization_id
      t.bigint :previous_shop_id
      t.text :purpose, null: false
      t.text :recipient, null: false
      t.string :status, null: false, default: "pending"
      t.integer :scope_version, null: false
      t.string :scope_digest, null: false, limit: 64
      t.datetime :submitted_at, null: false
      t.datetime :pending_expires_at, null: false
      t.datetime :decided_at
      t.datetime :authorization_expires_at
      t.datetime :revoked_at
      t.datetime :consumed_at
      t.datetime :closed_at
      t.text :decision_reason
      t.text :revocation_reason
      t.text :closure_reason
      t.timestamps
    end
    add_index :platform_export_authorizations, [ :id, :shop_id ], unique: true,
      name: "index_platform_export_authorizations_on_id_and_shop"
    add_index :platform_export_authorizations, [ :shop_id, :status, :pending_expires_at ],
      name: "index_platform_export_authorizations_for_pending"
    add_index :platform_export_authorizations, [ :shop_id, :status, :authorization_expires_at ],
      name: "index_platform_export_authorizations_for_approved"
    add_index :platform_export_authorizations, [ :shop_id, :closed_at ],
      name: "index_platform_export_authorizations_for_retention"
    add_index :platform_export_authorizations, :requested_by_id
    add_index :platform_export_authorizations, :decided_by_id
    add_index :platform_export_authorizations, :revoked_by_id
    add_index :platform_export_authorizations, [ :previous_authorization_id, :previous_shop_id ],
      name: "index_platform_export_authorizations_on_previous"
    add_foreign_key :platform_export_authorizations, :users, column: :requested_by_id, on_delete: :nullify
    add_foreign_key :platform_export_authorizations, :users, column: :decided_by_id, on_delete: :nullify
    add_foreign_key :platform_export_authorizations, :users, column: :revoked_by_id, on_delete: :nullify
    add_foreign_key :platform_export_authorizations, :platform_export_authorizations,
      column: [ :previous_authorization_id, :previous_shop_id ], primary_key: [ :id, :shop_id ],
      on_delete: :nullify
    add_check_constraint :platform_export_authorizations,
      "status IN ('pending', 'approved', 'refused', 'expired', 'revoked', 'consumed')",
      name: "platform_export_authorizations_status_check"
    add_check_constraint :platform_export_authorizations,
      "scope_version > 0 AND scope_digest ~ '^[0-9a-f]{64}$'",
      name: "platform_export_authorizations_scope_check"
    add_check_constraint :platform_export_authorizations,
      "pending_expires_at = submitted_at + interval '168 hours'",
      name: "platform_export_authorizations_pending_expiry_check"
    add_check_constraint :platform_export_authorizations,
      "authorization_expires_at IS NULL OR (decided_at IS NOT NULL AND authorization_expires_at = decided_at + interval '24 hours')",
      name: "platform_export_authorizations_approved_expiry_check"
    add_check_constraint :platform_export_authorizations,
      <<~SQL.squish,
        (status = 'pending' AND decided_at IS NULL AND authorization_expires_at IS NULL AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NULL)
        OR (status = 'approved' AND decided_at IS NOT NULL AND authorization_expires_at = decided_at + interval '24 hours' AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NULL)
        OR (status = 'refused' AND decided_at IS NOT NULL AND authorization_expires_at IS NULL AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NOT NULL)
        OR (status = 'expired' AND revoked_at IS NULL AND consumed_at IS NULL AND closed_at IS NOT NULL)
        OR (status = 'revoked' AND decided_at IS NOT NULL AND authorization_expires_at = decided_at + interval '24 hours' AND revoked_at IS NOT NULL AND length(btrim(revocation_reason)) > 0 AND consumed_at IS NULL AND closed_at IS NOT NULL)
        OR (status = 'consumed' AND decided_at IS NOT NULL AND authorization_expires_at = decided_at + interval '24 hours' AND consumed_at IS NOT NULL AND revoked_at IS NULL)
      SQL
      name: "platform_export_authorizations_state_check"
    add_check_constraint :platform_export_authorizations,
      "length(btrim(purpose)) > 0 AND length(btrim(recipient)) > 0",
      name: "platform_export_authorizations_request_details_check"
    add_check_constraint :platform_export_authorizations,
      "(previous_authorization_id IS NULL AND previous_shop_id IS NULL) OR (previous_authorization_id IS NOT NULL AND previous_shop_id = shop_id)",
      name: "platform_export_authorizations_previous_identity_check"

    create_table :platform_export_authorization_items do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :platform_export_authorization_id, null: false
      t.string :source_type, null: false
      t.bigint :source_shop_id
      t.bigint :order_id
      t.bigint :delivery_note_id
      t.bigint :invoice_draft_id
      t.bigint :invoice_draft_version_id
      t.uuid :source_reference, null: false
      t.string :snapshot_digest, null: false, limit: 64
      t.datetime :source_unavailable_at
      t.string :source_unavailable_reason
      t.timestamps
    end
    add_index :platform_export_authorization_items, [ :platform_export_authorization_id, :source_reference ],
      unique: true, name: "index_platform_export_authorization_items_identity"
    add_index :platform_export_authorization_items, :platform_export_authorization_id
    add_index :platform_export_authorization_items, :order_id
    add_index :platform_export_authorization_items, :delivery_note_id
    add_index :platform_export_authorization_items, :invoice_draft_version_id
    add_index :platform_export_authorization_items, [ :order_id, :source_shop_id ],
      name: "index_platform_export_authorization_items_on_order_source"
    add_index :platform_export_authorization_items, [ :delivery_note_id, :source_shop_id ],
      name: "index_platform_export_authorization_items_on_note_source"
    add_index :platform_export_authorization_items,
      [ :invoice_draft_version_id, :source_shop_id, :invoice_draft_id ],
      name: "index_platform_export_authorization_items_on_version_source"
    add_foreign_key :platform_export_authorization_items, :platform_export_authorizations,
      column: [ :platform_export_authorization_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :platform_export_authorization_items, :orders,
      column: [ :order_id, :source_shop_id ], primary_key: [ :id, :shop_id ], on_delete: :nullify
    add_foreign_key :platform_export_authorization_items, :delivery_notes,
      column: [ :delivery_note_id, :source_shop_id ], primary_key: [ :id, :shop_id ], on_delete: :nullify
    add_foreign_key :platform_export_authorization_items, :invoice_draft_versions,
      column: [ :invoice_draft_version_id, :source_shop_id, :invoice_draft_id ],
      primary_key: [ :id, :shop_id, :invoice_draft_id ], on_delete: :nullify
    add_check_constraint :platform_export_authorization_items,
      "source_type IN ('order', 'delivery_note', 'invoice_draft_version')",
      name: "platform_export_authorization_items_source_type_check"
    add_check_constraint :platform_export_authorization_items,
      <<~SQL.squish,
        (num_nonnulls(order_id, delivery_note_id, invoice_draft_version_id) = 0 AND source_shop_id IS NULL)
        OR (source_type = 'order' AND order_id IS NOT NULL AND delivery_note_id IS NULL AND invoice_draft_version_id IS NULL AND source_shop_id = shop_id)
        OR (source_type = 'delivery_note' AND order_id IS NULL AND delivery_note_id IS NOT NULL AND invoice_draft_version_id IS NULL AND source_shop_id = shop_id)
        OR (source_type = 'invoice_draft_version' AND order_id IS NULL AND delivery_note_id IS NULL AND invoice_draft_version_id IS NOT NULL AND source_shop_id = shop_id)
      SQL
      name: "platform_export_authorization_items_source_identity_check"
    add_check_constraint :platform_export_authorization_items,
      "(invoice_draft_version_id IS NULL) = (invoice_draft_id IS NULL)",
      name: "platform_export_authorization_items_invoice_identity_check"
    add_check_constraint :platform_export_authorization_items,
      "snapshot_digest ~ '^[0-9a-f]{64}$'",
      name: "platform_export_authorization_items_snapshot_digest_check"
    add_check_constraint :platform_export_authorization_items,
      "(source_unavailable_at IS NULL AND source_unavailable_reason IS NULL) OR (source_unavailable_at IS NOT NULL AND length(btrim(source_unavailable_reason)) > 0)",
      name: "platform_export_authorization_items_unavailable_check"

    create_table :platform_export_attempts do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :platform_export_authorization_id, null: false
      t.uuid :attempt_key, null: false
      t.string :status, null: false
      t.datetime :reserved_at, null: false
      t.datetime :finished_at
      t.datetime :reviewed_at
      t.datetime :resolved_at
      t.bigint :resolved_by_id
      t.string :content_digest, limit: 64
      t.string :resolution_outcome
      t.text :resolution_reason
      t.timestamps
    end
    add_index :platform_export_attempts, [ :platform_export_authorization_id, :shop_id ],
      unique: true, name: "index_platform_export_attempts_one_per_authorization"
    add_index :platform_export_attempts, [ :id, :platform_export_authorization_id, :shop_id ],
      unique: true, name: "index_platform_export_attempts_identity"
    add_index :platform_export_attempts, :attempt_key, unique: true
    add_index :platform_export_attempts, :resolved_by_id
    add_foreign_key :platform_export_attempts, :platform_export_authorizations,
      column: [ :platform_export_authorization_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :platform_export_attempts, :users, column: :resolved_by_id, on_delete: :nullify
    add_check_constraint :platform_export_attempts,
      "status IN ('reserved', 'completed', 'failed', 'uncertain', 'resolved')",
      name: "platform_export_attempts_status_check"
    add_check_constraint :platform_export_attempts,
      "content_digest IS NULL OR content_digest ~ '^[0-9a-f]{64}$'",
      name: "platform_export_attempts_content_digest_check"
    add_check_constraint :platform_export_attempts,
      "resolution_outcome IS NULL OR resolution_outcome IN ('not_restituted', 'server_completed', 'indeterminate')",
      name: "platform_export_attempts_resolution_outcome_check"
    add_check_constraint :platform_export_attempts,
      "(status = 'reserved' AND finished_at IS NULL AND resolved_at IS NULL AND reviewed_at IS NULL AND resolution_outcome IS NULL AND resolution_reason IS NULL) OR (status IN ('completed', 'failed', 'uncertain') AND finished_at IS NOT NULL AND resolved_at IS NULL AND reviewed_at IS NULL AND resolution_outcome IS NULL AND resolution_reason IS NULL) OR (status = 'resolved' AND finished_at IS NOT NULL AND resolved_at IS NOT NULL AND reviewed_at IS NOT NULL AND resolution_outcome IS NOT NULL AND length(btrim(resolution_reason)) > 0)",
      name: "platform_export_attempts_resolution_check"

    create_table :platform_export_authorization_events do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :platform_export_authorization_id, null: false
      t.bigint :platform_export_attempt_id
      t.bigint :attempt_authorization_id
      t.bigint :attempt_shop_id
      t.bigint :actor_id
      t.string :actor_type, null: false
      t.string :actor_reference, limit: 64
      t.string :actor_role
      t.string :action, null: false
      t.datetime :occurred_at, null: false
      t.string :scope_digest, null: false, limit: 64
      t.integer :evidence_version, null: false
      t.jsonb :evidence, null: false
      t.timestamps
    end
    add_index :platform_export_authorization_events,
      [ :platform_export_authorization_id, :occurred_at, :id ],
      name: "index_platform_export_authorization_events_timeline"
    add_index :platform_export_authorization_events,
      [ :platform_export_attempt_id, :attempt_authorization_id, :attempt_shop_id ],
      name: "index_platform_export_authorization_events_attempt"
    add_index :platform_export_authorization_events, :actor_id
    add_foreign_key :platform_export_authorization_events, :platform_export_authorizations,
      column: [ :platform_export_authorization_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :platform_export_authorization_events, :platform_export_attempts,
      column: [ :platform_export_attempt_id, :attempt_authorization_id, :attempt_shop_id ],
      primary_key: [ :id, :platform_export_authorization_id, :shop_id ], on_delete: :nullify
    add_foreign_key :platform_export_authorization_events, :users, column: :actor_id, on_delete: :nullify
    add_check_constraint :platform_export_authorization_events,
      "actor_type IN ('user', 'system')",
      name: "platform_export_authorization_events_actor_type_check"
    add_check_constraint :platform_export_authorization_events,
      "(actor_type = 'user' AND actor_reference ~ '^[0-9a-f]{64}$' AND actor_role IS NOT NULL) OR (actor_type = 'system' AND actor_reference IS NULL AND actor_role IS NULL AND actor_id IS NULL)",
      name: "platform_export_authorization_events_actor_check"
    add_check_constraint :platform_export_authorization_events,
      "(platform_export_attempt_id IS NULL AND attempt_authorization_id IS NULL AND attempt_shop_id IS NULL) OR (platform_export_attempt_id IS NOT NULL AND attempt_authorization_id = platform_export_authorization_id AND attempt_shop_id = shop_id)",
      name: "platform_export_authorization_events_attempt_identity_check"
    add_check_constraint :platform_export_authorization_events,
      "action IN ('submission', 'decision', 'expiration', 'revocation', 'reservation', 'result', 'review', 'resolution', 'closure')",
      name: "platform_export_authorization_events_action_check"
    add_check_constraint :platform_export_authorization_events,
      "scope_digest ~ '^[0-9a-f]{64}$' AND evidence_version > 0 AND jsonb_typeof(evidence) = 'object'",
      name: "platform_export_authorization_events_evidence_check"
  end
end

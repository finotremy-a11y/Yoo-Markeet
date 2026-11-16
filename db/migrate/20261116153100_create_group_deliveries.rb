class CreateGroupDeliveries < ActiveRecord::Migration[8.1]
  def change
    create_table :group_deliveries do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_id, null: false
      t.bigint :weekly_offer_id, null: false
      t.bigint :current_version_id
      t.string :status, null: false, default: "draft"
      t.integer :cohort_revision, null: false, default: 0
      t.timestamps
    end
    add_index :group_deliveries, [ :id, :shop_id ], unique: true
    add_index :group_deliveries, [ :id, :shop_id, :group_id, :weekly_offer_id ], unique: true, name: "group_deliveries_context_identity"
    add_index :group_deliveries, [ :shop_id, :group_id, :status ]
    add_index :group_deliveries, [ :weekly_offer_id, :group_id, :shop_id ]
    add_index :group_deliveries, :current_version_id
    add_foreign_key :group_deliveries, :shops
    add_foreign_key :group_deliveries, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_deliveries, :weekly_offer_targets,
      column: [ :weekly_offer_id, :group_id, :shop_id ], primary_key: [ :weekly_offer_id, :group_id, :shop_id ]
    add_check_constraint :group_deliveries, "status IN ('draft', 'confirmed', 'closed')", name: "group_deliveries_status"
    add_check_constraint :group_deliveries, "status = 'draft' OR current_version_id IS NOT NULL", name: "group_deliveries_confirmed_version"
    add_check_constraint :group_deliveries, "cohort_revision >= 0", name: "group_deliveries_cohort_revision"

    create_table :group_delivery_versions do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_delivery_id, null: false
      t.bigint :fulfillment_slot_id, null: false
      t.bigint :confirmed_by_id
      t.bigint :group_delivery_proposal_id
      t.integer :number, null: false
      t.datetime :final_fulfillment_at, null: false
      t.jsonb :fulfillment, null: false
      t.timestamps
    end
    add_index :group_delivery_versions, [ :group_delivery_id, :number ], unique: true
    add_index :group_delivery_versions, [ :id, :shop_id, :group_delivery_id ], unique: true, name: "group_delivery_versions_identity"
    add_index :group_delivery_versions, :shop_id
    add_index :group_delivery_versions, :fulfillment_slot_id
    add_index :group_delivery_versions, :confirmed_by_id
    add_index :group_delivery_versions, :group_delivery_proposal_id, unique: true, name: "group_delivery_versions_one_application"
    add_foreign_key :group_delivery_versions, :shops
    add_foreign_key :group_delivery_versions, :group_deliveries, column: [ :group_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_delivery_versions, :fulfillment_slots, column: [ :fulfillment_slot_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_delivery_versions, :users, column: :confirmed_by_id, on_delete: :nullify
    add_check_constraint :group_delivery_versions, "number > 0", name: "group_delivery_versions_number"
    add_foreign_key :group_deliveries, :group_delivery_versions,
      column: [ :current_version_id, :shop_id, :id ], primary_key: [ :id, :shop_id, :group_delivery_id ],
      name: "group_deliveries_current_version"

    create_table :group_delivery_proposals do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_delivery_id, null: false
      t.bigint :source_version_id, null: false
      t.bigint :target_slot_id, null: false
      t.bigint :proposed_by_id
      t.bigint :place_choice_event_id
      t.integer :source_cohort_revision, null: false
      t.jsonb :proposed_fulfillment, null: false
      t.datetime :final_fulfillment_at, null: false
      t.text :reason
      t.string :status, null: false, default: "pending"
      t.datetime :resolved_at
      t.string :idempotency_key, null: false
      t.timestamps
    end
    add_index :group_delivery_proposals, [ :id, :shop_id, :group_delivery_id ], unique: true, name: "group_delivery_proposals_identity"
    add_index :group_delivery_proposals, [ :group_delivery_id, :idempotency_key ], unique: true, name: "group_delivery_proposals_operation"
    add_index :group_delivery_proposals, :group_delivery_id, unique: true, where: "status = 'pending'", name: "group_delivery_one_pending_proposal"
    add_index :group_delivery_proposals, :shop_id
    add_index :group_delivery_proposals, :source_version_id
    add_index :group_delivery_proposals, :target_slot_id
    add_index :group_delivery_proposals, :proposed_by_id
    add_index :group_delivery_proposals, :place_choice_event_id
    add_foreign_key :group_delivery_proposals, :shops
    add_foreign_key :group_delivery_proposals, :group_deliveries, column: [ :group_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_delivery_proposals, :group_delivery_versions,
      column: [ :source_version_id, :shop_id, :group_delivery_id ], primary_key: [ :id, :shop_id, :group_delivery_id ], name: "group_delivery_proposal_source"
    add_foreign_key :group_delivery_proposals, :fulfillment_slots, column: [ :target_slot_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_delivery_proposals, :users, column: :proposed_by_id, on_delete: :nullify
    add_foreign_key :group_delivery_proposals, :group_events, column: :place_choice_event_id
    add_check_constraint :group_delivery_proposals, "status IN ('pending', 'applied', 'denied', 'withdrawn', 'voided')", name: "group_delivery_proposals_status"
    add_check_constraint :group_delivery_proposals, "(status = 'pending') = (resolved_at IS NULL)", name: "group_delivery_proposals_resolution"
    add_foreign_key :group_delivery_versions, :group_delivery_proposals,
      column: [ :group_delivery_proposal_id, :shop_id, :group_delivery_id ], primary_key: [ :id, :shop_id, :group_delivery_id ], name: "group_delivery_version_proposal"

    add_reference :carts, :group_delivery, foreign_key: false
    add_foreign_key :carts, :group_deliveries, column: [ :group_delivery_id, :shop_id ], primary_key: [ :id, :shop_id ]
    %i[group weekly_offer group_delivery group_delivery_version].each { |name| add_reference :orders, name, foreign_key: false }
    add_index :orders, [ :id, :shop_id, :group_delivery_id ], unique: true, name: "orders_group_delivery_identity"
    add_foreign_key :orders, :group_deliveries,
      column: [ :group_delivery_id, :shop_id, :group_id, :weekly_offer_id ],
      primary_key: [ :id, :shop_id, :group_id, :weekly_offer_id ], name: "orders_group_context"
    add_foreign_key :orders, :group_delivery_versions,
      column: [ :group_delivery_version_id, :shop_id, :group_delivery_id ],
      primary_key: [ :id, :shop_id, :group_delivery_id ], name: "orders_group_delivery_version"
    add_check_constraint :orders,
      "(group_id IS NULL AND weekly_offer_id IS NULL AND group_delivery_id IS NULL AND group_delivery_version_id IS NULL) OR " \
      "(group_id IS NOT NULL AND weekly_offer_id IS NOT NULL AND group_delivery_id IS NOT NULL AND group_delivery_version_id IS NOT NULL)",
      name: "orders_complete_group_context"

    create_table :group_delivery_responses do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_delivery_id, null: false
      t.bigint :group_delivery_proposal_id, null: false
      t.bigint :order_id
      t.bigint :buyer_id
      t.integer :source_fulfillment_revision, null: false
      t.string :decision, null: false, default: "pending"
      t.datetime :responded_at
      t.timestamps
    end
    add_index :group_delivery_responses, [ :group_delivery_proposal_id, :order_id ], unique: true, name: "group_delivery_responses_one_order"
    add_index :group_delivery_responses, :shop_id
    add_index :group_delivery_responses, :group_delivery_id
    add_index :group_delivery_responses, :order_id
    add_index :group_delivery_responses, :buyer_id
    add_foreign_key :group_delivery_responses, :shops
    add_foreign_key :group_delivery_responses, :group_delivery_proposals,
      column: [ :group_delivery_proposal_id, :shop_id, :group_delivery_id ],
      primary_key: [ :id, :shop_id, :group_delivery_id ], name: "group_delivery_response_proposal"
    add_foreign_key :group_delivery_responses, :orders,
      column: [ :order_id, :shop_id, :group_delivery_id ], primary_key: [ :id, :shop_id, :group_delivery_id ], name: "group_delivery_response_order"
    add_foreign_key :group_delivery_responses, :users, column: :buyer_id, on_delete: :nullify
    add_check_constraint :group_delivery_responses, "decision IN ('pending', 'accepted', 'denied')", name: "group_delivery_responses_decision"
    add_check_constraint :group_delivery_responses, "(decision = 'pending') = (responded_at IS NULL)", name: "group_delivery_responses_date"
  end
end

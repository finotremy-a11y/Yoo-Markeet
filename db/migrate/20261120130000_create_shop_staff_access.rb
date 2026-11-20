class CreateShopStaffAccess < ActiveRecord::Migration[8.1]
  PERMISSIONS = %w[catalog stock orders deliveries payments messaging communications group_offers
                   professional_customers invoice_drafts exports staff].freeze
  ACTIONS = %w[invited invitation_revoked invitation_expired accepted granted withdrawn revoked].freeze

  def change
    create_table :shop_staff_memberships do |t|
      t.references :shop, null: false, foreign_key: true, index: false
      t.references :user, null: false, foreign_key: true, index: false
      t.string :status, null: false, default: "active"
      t.datetime :accepted_at, null: false
      t.datetime :revoked_at
      t.references :revoked_by, foreign_key: { to_table: :users }
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :shop_staff_memberships, [ :shop_id, :user_id ], unique: true
    add_index :shop_staff_memberships, [ :id, :shop_id ], unique: true
    add_index :shop_staff_memberships, [ :user_id, :status ]
    add_check_constraint :shop_staff_memberships,
      "(status = 'active' AND revoked_at IS NULL AND revoked_by_id IS NULL) OR " \
      "(status = 'revoked' AND revoked_at IS NOT NULL)",
      name: "shop_staff_memberships_status_check"

    create_table :shop_staff_permissions do |t|
      t.references :shop, null: false, foreign_key: true
      t.bigint :shop_staff_membership_id, null: false
      t.string :permission, null: false
      t.references :granted_by, null: false, foreign_key: { to_table: :users }
      t.datetime :granted_at, null: false
      t.timestamps
    end
    add_index :shop_staff_permissions, [ :shop_staff_membership_id, :permission ], unique: true,
      name: "index_shop_staff_permissions_on_membership_and_permission"
    add_foreign_key :shop_staff_permissions, :shop_staff_memberships,
      column: [ :shop_staff_membership_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :shop_staff_permissions, "permission IN (#{quoted(PERMISSIONS)})",
      name: "shop_staff_permissions_permission_check"

    create_table :shop_staff_events do |t|
      t.references :shop, null: false, foreign_key: true, index: false
      t.references :actor, null: false, foreign_key: { to_table: :users }
      t.references :subject_user, foreign_key: { to_table: :users }
      t.bigint :shop_staff_membership_id
      t.uuid :invitation_reference
      t.string :action, null: false
      t.string :permission
      t.datetime :occurred_at, null: false
      t.timestamps
    end
    add_index :shop_staff_events, [ :shop_id, :occurred_at ]
    add_index :shop_staff_events, :shop_staff_membership_id
    add_index :shop_staff_events, :invitation_reference
    add_foreign_key :shop_staff_events, :shop_staff_memberships,
      column: [ :shop_staff_membership_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_check_constraint :shop_staff_events, "action IN (#{quoted(ACTIONS)})",
      name: "shop_staff_events_action_check"
    add_check_constraint :shop_staff_events,
      "(action IN ('granted', 'withdrawn')) = (permission IS NOT NULL) OR action = 'invited'",
      name: "shop_staff_events_permission_check"
    add_check_constraint :shop_staff_events,
      "permission IS NULL OR permission IN (#{quoted(PERMISSIONS)})",
      name: "shop_staff_events_permission_value_check"
  end

  private
    def quoted(values)
      values.map { |value| "'#{value}'" }.join(", ")
    end
end

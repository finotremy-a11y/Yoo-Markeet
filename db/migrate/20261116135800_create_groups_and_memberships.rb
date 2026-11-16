class CreateGroupsAndMemberships < ActiveRecord::Migration[8.1]
  def change
    create_table :groups do |t|
      t.bigint :shop_id, null: false
      t.bigint :fulfillment_point_id
      t.string :name, null: false
      t.string :status, null: false, default: "forming"
      t.integer :revision, null: false, default: 0
      t.datetime :suspended_at
      t.string :suspension_reason
      t.timestamps
    end
    add_index :groups, [ :id, :shop_id ], unique: true
    add_index :groups, [ :shop_id, :status, :id ]
    add_index :groups, [ :fulfillment_point_id, :shop_id ]
    add_foreign_key :groups, :shops, column: :shop_id
    add_foreign_key :groups, :fulfillment_points, column: [ :fulfillment_point_id, :shop_id ],
      primary_key: [ :id, :shop_id ]
    add_check_constraint :groups, "status IN ('forming', 'active', 'suspended', 'closed')", name: "groups_status_check"
    add_check_constraint :groups, "revision >= 0", name: "groups_revision_check"
    add_check_constraint :groups, "(status = 'suspended') = (suspended_at IS NOT NULL)", name: "groups_suspension_check"

    create_table :group_requests do |t|
      t.bigint :shop_id, null: false
      t.bigint :requested_by_id, null: false
      t.string :representative_name, null: false
      t.string :representative_role, null: false
      t.string :group_name, null: false
      t.string :status, null: false, default: "pending"
      t.bigint :decided_by_id
      t.datetime :decided_at
      t.string :decision_reason
      t.timestamps
    end
    add_index :group_requests, [ :id, :shop_id ], unique: true
    add_index :group_requests, [ :shop_id, :status, :created_at ]
    add_index :group_requests, :requested_by_id
    add_index :group_requests, :decided_by_id
    add_foreign_key :group_requests, :shops, column: :shop_id
    add_foreign_key :group_requests, :users, column: :requested_by_id
    add_foreign_key :group_requests, :users, column: :decided_by_id
    add_check_constraint :group_requests, "status IN ('pending', 'accepted', 'refused')", name: "group_requests_status_check"
    add_check_constraint :group_requests, "(status = 'pending') = (decided_at IS NULL AND decided_by_id IS NULL)", name: "group_requests_decision_check"

    create_table :group_memberships do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_id, null: false
      t.bigint :user_id, null: false
      t.string :role, null: false
      t.string :status, null: false, default: "active"
      t.datetime :joined_at, null: false
      t.datetime :left_at
      t.string :departure_reason
      t.datetime :suspended_at
      t.string :suspension_reason
      t.timestamps
    end
    add_index :group_memberships, [ :group_id, :user_id ], unique: true
    add_index :group_memberships, [ :id, :shop_id ], unique: true
    add_index :group_memberships, [ :shop_id, :user_id, :status ]
    add_index :group_memberships, :group_id, unique: true, where: "role = 'primary'",
      name: "index_group_memberships_on_single_primary"
    add_index :group_memberships, :group_id, unique: true, where: "role = 'deputy' AND status = 'active'",
      name: "index_group_memberships_on_single_active_deputy"
    add_foreign_key :group_memberships, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_memberships, :shops, column: :shop_id
    add_foreign_key :group_memberships, :users, column: :user_id
    add_check_constraint :group_memberships, "role IN ('member', 'primary', 'deputy')", name: "group_memberships_role_check"
    add_check_constraint :group_memberships, "status IN ('active', 'suspended', 'left', 'removed')", name: "group_memberships_status_check"
    add_check_constraint :group_memberships, "(status IN ('left', 'removed')) = (left_at IS NOT NULL)", name: "group_memberships_departure_check"
    add_check_constraint :group_memberships, "(status = 'suspended') = (suspended_at IS NOT NULL)", name: "group_memberships_suspension_check"

    create_table :group_consents do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_id, null: false
      t.bigint :recorded_by_id, null: false
      t.string :representative_name, null: false
      t.string :representative_role, null: false
      t.string :designated_email, null: false
      t.string :designated_role, null: false
      t.datetime :confirmed_at, null: false
      t.string :confirmation_channel, null: false
      t.timestamps
    end
    add_index :group_consents, [ :id, :shop_id ], unique: true
    add_index :group_consents, [ :group_id, :confirmed_at ]
    add_foreign_key :group_consents, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_consents, :shops, column: :shop_id
    add_foreign_key :group_consents, :users, column: :recorded_by_id

    create_table :group_invitations do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_id, null: false
      t.bigint :invited_by_id, null: false
      t.bigint :group_consent_id
      t.string :recipient_email, null: false
      t.string :role, null: false
      t.string :token_digest, null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :group_invitations, :token_digest, unique: true
    add_index :group_invitations, [ :group_id, :recipient_email, :created_at ]
    add_index :group_invitations, [ :shop_id, :created_at ]
    add_index :group_invitations, [ :id, :shop_id ], unique: true
    add_index :group_invitations, :group_consent_id
    add_foreign_key :group_invitations, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_invitations, :shops, column: :shop_id
    add_foreign_key :group_invitations, :users, column: :invited_by_id
    add_foreign_key :group_invitations, :group_consents, column: [ :group_consent_id, :shop_id ],
      primary_key: [ :id, :shop_id ]
    add_check_constraint :group_invitations, "role IN ('member', 'primary', 'deputy')", name: "group_invitations_role_check"
    add_check_constraint :group_invitations, "expires_at > created_at", name: "group_invitations_expiration_check"
    add_check_constraint :group_invitations, "NOT (accepted_at IS NOT NULL AND revoked_at IS NOT NULL)", name: "group_invitations_terminal_state_check"

    create_table :group_events do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_id, null: false
      t.bigint :actor_id
      t.string :event_type, null: false
      t.jsonb :changes, null: false, default: {}
      t.datetime :occurred_at, null: false
      t.timestamps
    end
    add_index :group_events, [ :group_id, :occurred_at, :id ]
    add_index :group_events, [ :id, :shop_id ], unique: true
    add_foreign_key :group_events, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_events, :shops, column: :shop_id
    add_foreign_key :group_events, :users, column: :actor_id

    create_table :group_notifications do |t|
      t.bigint :shop_id, null: false
      t.bigint :group_id, null: false
      t.bigint :group_event_id, null: false
      t.bigint :recipient_id, null: false
      t.string :kind, null: false
      t.datetime :email_delivered_at
      t.datetime :email_suppressed_at
      t.datetime :next_email_attempt_at
      t.integer :email_attempts, null: false, default: 0
      t.string :last_email_error
      t.timestamps
    end
    add_index :group_notifications, [ :group_event_id, :recipient_id, :kind ], unique: true,
      name: "index_group_notifications_on_event_recipient_kind"
    add_index :group_notifications, [ :id, :shop_id ], unique: true
    add_index :group_notifications, [ :email_delivered_at, :email_suppressed_at, :next_email_attempt_at ],
      name: "index_group_notifications_pending_email"
    add_foreign_key :group_notifications, :groups, column: [ :group_id, :shop_id ], primary_key: [ :id, :shop_id ]
    add_foreign_key :group_notifications, :group_events, column: [ :group_event_id, :shop_id ],
      primary_key: [ :id, :shop_id ]
    add_foreign_key :group_notifications, :shops, column: :shop_id
    add_foreign_key :group_notifications, :users, column: :recipient_id
    add_check_constraint :group_notifications, "email_attempts >= 0", name: "group_notifications_attempts_check"
  end
end

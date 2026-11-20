class CreateShopStaffInvitations < ActiveRecord::Migration[8.1]
  PERMISSIONS = %w[catalog stock orders deliveries payments messaging communications group_offers
                   professional_customers invoice_drafts exports staff].freeze

  def change
    create_table :shop_staff_invitations do |t|
      t.references :shop, null: false, foreign_key: true, index: false
      t.references :invited_by, null: false, foreign_key: { to_table: :users }
      t.string :recipient_email, null: false
      t.string :token_digest, null: false
      t.string :permissions, array: true, null: false, default: []
      t.uuid :invitation_reference, null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.datetime :revoked_at
      t.timestamps
    end
    add_index :shop_staff_invitations, :token_digest, unique: true
    add_index :shop_staff_invitations, :invitation_reference, unique: true
    add_index :shop_staff_invitations, [ :id, :shop_id ], unique: true
    add_index :shop_staff_invitations, [ :shop_id, :created_at ]
    add_index :shop_staff_invitations, [ :shop_id, :recipient_email, :expires_at ],
      name: "index_shop_staff_invitations_on_shop_recipient_expiry"
    add_index :shop_staff_invitations, :expires_at
    add_check_constraint :shop_staff_invitations, "accepted_at IS NULL OR revoked_at IS NULL",
      name: "shop_staff_invitations_terminal_check"
    add_check_constraint :shop_staff_invitations,
      "permissions <@ ARRAY[#{PERMISSIONS.map { "'#{_1}'" }.join(", ")}]::varchar[]",
      name: "shop_staff_invitations_permissions_check"
    add_check_constraint :shop_staff_invitations, "char_length(recipient_email) <= 254",
      name: "shop_staff_invitations_email_length_check"
    add_check_constraint :shop_staff_invitations, "expires_at > created_at",
      name: "shop_staff_invitations_expiry_check"

    # The retention job records the expiry of a never-used invitation without any human actor.
    change_column_null :shop_staff_events, :actor_id, true
    add_check_constraint :shop_staff_events, "actor_id IS NOT NULL OR action = 'invitation_expired'",
      name: "shop_staff_events_actor_check"
  end
end

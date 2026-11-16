class AddGroupQueryIndexes < ActiveRecord::Migration[8.1]
  def change
    add_index :group_consents, :shop_id
    add_index :group_consents, [ :group_id, :shop_id ]

    add_index :group_invitations, :invited_by_id
    add_index :group_invitations, [ :invited_by_id, :role, :created_at ],
      name: "index_group_invitations_on_sender_role_time"
    add_index :group_invitations, [ :group_id, :shop_id ]
    add_index :group_invitations, [ :group_id, :recipient_email, :role, :expires_at ],
      name: "index_group_invitations_on_group_recipient_role_expiry"

    add_index :group_events, :shop_id
    add_index :group_events, :actor_id
    add_index :group_events, [ :group_id, :shop_id ]

    add_index :group_notifications, :shop_id
    add_index :group_notifications, :recipient_id
    add_index :group_notifications, [ :group_id, :shop_id ]
  end
end

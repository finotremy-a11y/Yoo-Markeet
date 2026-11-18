class AddRevocationToConversationParticipants < ActiveRecord::Migration[8.1]
  def change
    add_column :conversation_participants, :revoked_at, :datetime
    add_index :conversation_participants, [ :user_id, :conversation_id ], where: "revoked_at IS NULL",
      name: "conversation_participants_active_user"
  end
end

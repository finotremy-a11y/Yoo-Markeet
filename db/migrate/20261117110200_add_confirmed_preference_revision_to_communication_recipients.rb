class AddConfirmedPreferenceRevisionToCommunicationRecipients < ActiveRecord::Migration[8.1]
  def change
    add_column :communication_recipients, :confirmed_preference_revision, :integer, null: false, default: 0
    add_check_constraint :communication_recipients, "confirmed_preference_revision >= 0",
      name: "communication_recipients_preference_revision_check"
  end
end

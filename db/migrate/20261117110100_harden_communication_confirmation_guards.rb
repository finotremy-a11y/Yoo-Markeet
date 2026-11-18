class HardenCommunicationConfirmationGuards < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :communications,
      "status <> 'confirmed' OR (confirmed_revision IS NOT NULL AND confirmed_recipients_digest IS NOT NULL)",
      name: "communications_confirmed_values_not_null"
    add_check_constraint :communications,
      "weekly_offer_id IS NULL OR (scope_kind = 'shop' AND target_kind = 'groups' AND category = 'promotions')",
      name: "communications_weekly_offer_promotion_check"
  end
end

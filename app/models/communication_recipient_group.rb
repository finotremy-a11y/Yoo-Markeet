class CommunicationRecipientGroup < ApplicationRecord
  belongs_to :communication_recipient
  belongs_to :group

  validates :membership_joined_at, presence: true
  validate :group_matches_target_context
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def group_matches_target_context
      communication = communication_recipient&.communication
      valid = communication&.target_kind == "groups" && ActsAsTenant.with_tenant(communication.shop) do
        shop_id == communication.shop_id && group&.shop_id == communication.shop_id &&
          communication.communication_targets.exists?(group_id: group.id)
      end
      errors.add(:group, :invalid) unless valid
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

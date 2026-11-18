# == Schema Information
#
# Table name: communication_recipient_groups
#
#  id                         :bigint           not null, primary key
#  membership_joined_at       :datetime         not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  communication_recipient_id :bigint           not null
#  group_id                   :bigint           not null
#  shop_id                    :bigint           not null
#
# Indexes
#
#  idx_on_communication_recipient_id_9a2da7f1b8                 (communication_recipient_id)
#  index_communication_recipient_groups_on_group_id             (group_id)
#  index_communication_recipient_groups_on_recipient_and_group  (communication_recipient_id,group_id) UNIQUE
#  index_communication_recipient_groups_on_shop_id              (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([communication_recipient_id, shop_id] => communication_recipients[id, shop_id])
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (communication_recipient_id => communication_recipients.id)
#  fk_rails_...  (group_id => groups.id)
#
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

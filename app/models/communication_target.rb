# == Schema Information
#
# Table name: communication_targets
#
#  id               :bigint           not null, primary key
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  communication_id :bigint           not null
#  group_id         :bigint
#  shop_id          :bigint
#  user_id          :bigint
#
# Indexes
#
#  index_communication_targets_on_communication_and_group  (communication_id,group_id) UNIQUE WHERE (group_id IS NOT NULL)
#  index_communication_targets_on_communication_and_user   (communication_id,user_id) UNIQUE WHERE (user_id IS NOT NULL)
#  index_communication_targets_on_communication_id         (communication_id)
#  index_communication_targets_on_group_id                 (group_id)
#  index_communication_targets_on_shop_id                  (shop_id)
#  index_communication_targets_on_user_id                  (user_id)
#
# Foreign Keys
#
#  fk_rails_...  ([communication_id, shop_id] => communications[id, shop_id])
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (communication_id => communications.id)
#  fk_rails_...  (group_id => groups.id)
#  fk_rails_...  (user_id => users.id)
#
class CommunicationTarget < ApplicationRecord
  belongs_to :communication
  belongs_to :group, optional: true
  belongs_to :user, optional: true

  validate :target_matches_communication
  before_update :prevent_changes
  before_destroy :prevent_confirmed_changes

  private
    def target_matches_communication
      valid = case communication&.target_kind
      when "groups"
        ActsAsTenant.with_tenant(communication.shop) do
          group && user_id.nil? && shop_id == communication.shop_id && group.shop_id == communication.shop_id
        end
      when *Communication::PLATFORM_TARGET_KINDS
        user && group_id.nil? && shop_id.nil? && user.active? && user.email_verified?
      else
        false
      end
      errors.add(:base, :invalid) unless valid
    end

    def prevent_confirmed_changes
      return if communication&.draft?

      errors.add(:base, :invalid)
      throw :abort
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

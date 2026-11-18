# == Schema Information
#
# Table name: group_delivery_versions
#
#  id                         :bigint           not null, primary key
#  final_fulfillment_at       :datetime         not null
#  fulfillment                :jsonb            not null
#  number                     :integer          not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  confirmed_by_id            :bigint
#  fulfillment_slot_id        :bigint           not null
#  group_delivery_id          :bigint           not null
#  group_delivery_proposal_id :bigint
#  shop_id                    :bigint           not null
#
# Indexes
#
#  group_delivery_versions_identity                               (id,shop_id,group_delivery_id) UNIQUE
#  group_delivery_versions_one_application                        (group_delivery_proposal_id) UNIQUE
#  index_group_delivery_versions_on_confirmed_by_id               (confirmed_by_id)
#  index_group_delivery_versions_on_fulfillment_slot_id           (fulfillment_slot_id)
#  index_group_delivery_versions_on_group_delivery_id_and_number  (group_delivery_id,number) UNIQUE
#  index_group_delivery_versions_on_shop_id                       (shop_id)
#
# Foreign Keys
#
#  fk_rails_...                     ([fulfillment_slot_id, shop_id] => fulfillment_slots[id, shop_id])
#  fk_rails_...                     ([group_delivery_id, shop_id] => group_deliveries[id, shop_id])
#  fk_rails_...                     (confirmed_by_id => users.id) ON DELETE => nullify
#  fk_rails_...                     (shop_id => shops.id)
#  group_delivery_version_proposal  ([group_delivery_proposal_id, shop_id, group_delivery_id] => group_delivery_proposals[id, shop_id, group_delivery_id])
#
class GroupDeliveryVersion < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :group_delivery
  belongs_to :fulfillment_slot
  belongs_to :confirmed_by, class_name: "User", optional: true
  belongs_to :group_delivery_proposal, optional: true

  validates :number, numericality: { only_integer: true, greater_than: 0 }
  validates :fulfillment, :final_fulfillment_at, presence: true
  validate :context_matches
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def context_matches
      errors.add(:group_delivery, :invalid) unless group_delivery&.shop_id == shop_id
      errors.add(:fulfillment_slot, :invalid) unless fulfillment_slot&.shop_id == shop_id
      return unless fulfillment_slot && final_fulfillment_at

      unless final_fulfillment_at >= fulfillment_slot.starts_at && final_fulfillment_at < fulfillment_slot.ends_at
        errors.add(:final_fulfillment_at, :invalid)
      end
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

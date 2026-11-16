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

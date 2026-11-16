class FulfillmentSlot < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :fulfillment_point

  validates :starts_at, :ends_at, :closes_at, presence: true
  validates :capacity, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 2_147_483_647 }
  validate :point_matches_shop
  validate :chronological_times
  validate :preserve_committed_slot, on: :update
  after_update :record_configuration_change

  private
    def preserve_committed_slot
      return if (changes_to_save.keys & %w[capacity starts_at ends_at fulfillment_point_id]).empty?

      occupied = Order.occupying_slot.where(fulfillment_slot_id: id).count + anonymized_occupancy_count
      errors.add(:capacity, I18n.t("fulfillment.below_occupancy")) if capacity && capacity < occupied
      if occupied.positive? && (changes_to_save.keys & %w[starts_at ends_at fulfillment_point_id]).any?
        errors.add(:base, I18n.t("fulfillment.committed_configuration"))
      end
    end

    def record_configuration_change
      fields = saved_changes.keys - %w[updated_at anonymized_occupancy_count]
      return if fields.empty?

      FulfillmentConfigurationEvent.create!(shop: shop, record_type: self.class.name, record_id: id, changed_fields: fields)
    end

    def point_matches_shop
      errors.add(:fulfillment_point, :invalid) unless fulfillment_point && fulfillment_point.shop_id == shop_id
    end

    def chronological_times
      return if starts_at.blank? || ends_at.blank?

      errors.add(:ends_at, :invalid) unless starts_at < ends_at
    end
end

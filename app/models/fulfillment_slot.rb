# == Schema Information
#
# Table name: fulfillment_slots
#
#  id                         :bigint           not null, primary key
#  active                     :boolean          default(TRUE), not null
#  anonymized_occupancy_count :integer          default(0), not null
#  capacity                   :integer          not null
#  closes_at                  :datetime         not null
#  ends_at                    :datetime         not null
#  starts_at                  :datetime         not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  fulfillment_point_id       :bigint           not null
#  shop_id                    :bigint           not null
#
# Indexes
#
#  index_fulfillment_slots_on_availability          (shop_id,fulfillment_point_id,active,closes_at)
#  index_fulfillment_slots_on_fulfillment_point_id  (fulfillment_point_id)
#  index_fulfillment_slots_on_id_and_shop_id        (id,shop_id) UNIQUE
#  index_fulfillment_slots_on_shop_id               (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([fulfillment_point_id, shop_id] => fulfillment_points[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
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

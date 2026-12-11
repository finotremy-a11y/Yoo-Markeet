# == Schema Information
#
# Table name: fulfillment_points
#
#  id              :bigint           not null, primary key
#  active          :boolean          default(TRUE), not null
#  fee_cents       :integer          default(0), not null
#  fee_price_basis :string
#  instructions    :text             default(""), not null
#  location        :text             not null
#  mode            :string           not null
#  name            :string           not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  shop_id         :bigint           not null
#
# Indexes
#
#  index_fulfillment_points_on_id_and_shop_id      (id,shop_id) UNIQUE
#  index_fulfillment_points_on_shop_id             (shop_id)
#  index_fulfillment_points_on_shop_id_and_active  (shop_id,active)
#
# Foreign Keys
#
#  fk_rails_...  (shop_id => shops.id)
#
class FulfillmentPoint < ApplicationRecord
  acts_as_tenant :shop

  has_many :fulfillment_slots, dependent: :restrict_with_error
  has_many :groups, dependent: :restrict_with_error

  validates :mode, inclusion: { in: %w[pickup delivery] }
  validates :name, presence: true, length: { maximum: 200 }
  validates :location, presence: true, length: { maximum: 2000 }
  validates :instructions, length: { maximum: 2000 }
  validates :fee_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 2_147_483_647 }
  validates :fee_price_basis, inclusion: { in: %w[ht ttc] }, allow_nil: true
  validate :preserve_committed_location, on: :update
  after_update :record_configuration_change

  private
    def preserve_committed_location
      return if (changes_to_save.keys & %w[mode name location instructions]).empty?
      return unless Order.occupying_slot.where(fulfillment_slot_id: fulfillment_slots.select(:id)).exists? ||
        fulfillment_slots.where("anonymized_occupancy_count > 0").exists?

      errors.add(:base, I18n.t("fulfillment.committed_configuration"))
    end

    def record_configuration_change
      fields = saved_changes.keys - %w[updated_at]
      return if fields.empty?

      FulfillmentConfigurationEvent.create!(shop: shop, record_type: self.class.name, record_id: id, changed_fields: fields)
    end
end

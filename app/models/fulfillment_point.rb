class FulfillmentPoint < ApplicationRecord
  acts_as_tenant :shop

  has_many :fulfillment_slots, dependent: :restrict_with_error

  validates :mode, inclusion: { in: %w[pickup delivery] }
  validates :name, presence: true, length: { maximum: 200 }
  validates :location, presence: true, length: { maximum: 2000 }
  validates :instructions, length: { maximum: 2000 }
  validates :fee_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0, less_than_or_equal_to: 2_147_483_647 }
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

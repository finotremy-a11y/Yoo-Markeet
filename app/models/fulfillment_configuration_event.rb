class FulfillmentConfigurationEvent < ApplicationRecord
  acts_as_tenant :shop

  validates :record_type, inclusion: { in: %w[FulfillmentPoint FulfillmentSlot] }
  validates :record_id, :changed_fields, presence: true
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

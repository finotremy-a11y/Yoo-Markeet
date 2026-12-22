class BillingEligibilityReview < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_incident
  belongs_to :actor, class_name: "User"

  validates :request_key, presence: true, format: { with: BillingEmailDelivery::UUID_FORMAT },
    uniqueness: { scope: :shop_id }
  validate :declaration_is_an_object
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def declaration_is_an_object
      errors.add(:declaration, :invalid) unless declaration.is_a?(Hash)
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

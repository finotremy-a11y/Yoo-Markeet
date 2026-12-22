class BillingEligibilityDecision < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_eligibility_review
  belongs_to :billing_incident
  belongs_to :actor, class_name: "User"

  validates :request_key, presence: true, format: { with: BillingEmailDelivery::UUID_FORMAT },
    uniqueness: { scope: :shop_id }
  validates :outcome, inclusion: { in: %w[approved rejected] }
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

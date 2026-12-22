class BillingLocalSimulation < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :billing_email_delivery
  belongs_to :billing_execution_authorization

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

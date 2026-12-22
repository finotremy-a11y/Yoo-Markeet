class BillingHistoricalAuditEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :audit_case, class_name: "BillingHistoricalAuditCase", inverse_of: :events
  belongs_to :actor, class_name: "User"
  belongs_to :professional_customer, optional: true

  encrypts :protected_details

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

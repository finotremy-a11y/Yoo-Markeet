class BillingHistoricalAuditCase < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :invoice, class_name: "BillingDocument"
  belongs_to :created_by, class_name: "User"
  has_many :events, class_name: "BillingHistoricalAuditEvent", foreign_key: :audit_case_id,
    inverse_of: :audit_case, dependent: :restrict_with_exception

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

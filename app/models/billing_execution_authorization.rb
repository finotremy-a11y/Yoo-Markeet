class BillingExecutionAuthorization < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :billing_email_delivery
  belongs_to :predecessor_delivery, class_name: "BillingEmailDelivery", optional: true
  has_many :billing_execution_evidences, dependent: :restrict_with_exception
  has_many :billing_execution_eligibility_evidences, dependent: :restrict_with_exception

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

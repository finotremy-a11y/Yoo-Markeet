class BillingCreditLine < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :original_invoice, class_name: "BillingDocument"
  belongs_to :billing_invoice_line

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

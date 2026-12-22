class BillingInvoiceLine < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :delivery_note
  has_many :billing_credit_lines, dependent: :restrict_with_error

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

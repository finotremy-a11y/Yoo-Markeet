class BillingCreditFee < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :original_invoice, class_name: "BillingDocument", inverse_of: :credited_invoice_fees
  belongs_to :billing_invoice_fee

  validates :document_kind, inclusion: { in: [ "credit" ] }
  validates :billing_invoice_fee_id, uniqueness: { scope: :billing_document_id }
  validates :base_cents, :commercial_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :nonzero_amounts
  validate :object_data
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def nonzero_amounts
      errors.add(:base, :invalid) if base_cents == 0 && commercial_cents == 0
    end

    def object_data
      errors.add(:data, :invalid) unless data.is_a?(Hash)
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

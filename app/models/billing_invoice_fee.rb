class BillingInvoiceFee < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :delivery_note
  belongs_to :actor, class_name: "User"
  has_many :billing_credit_fees, dependent: :restrict_with_error

  validates :allocation_key, presence: true, uniqueness: { scope: [ :billing_document_id, :delivery_note_id ] }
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

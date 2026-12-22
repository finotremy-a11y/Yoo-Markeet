class BillingDocument < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_issuer, optional: true
  belongs_to :invoice_draft, optional: true
  belongs_to :invoice_draft_version, optional: true
  belongs_to :original_invoice, class_name: "BillingDocument", optional: true
  has_many :billing_document_deliveries, dependent: :restrict_with_error
  has_many :delivery_notes, through: :billing_document_deliveries
  has_many :billing_invoice_lines, dependent: :restrict_with_error
  has_many :billing_credit_lines, dependent: :restrict_with_error
  has_many :billing_invoice_fees, dependent: :restrict_with_error
  has_many :billing_credit_fees, dependent: :restrict_with_error
  has_many :credited_invoice_fees, class_name: "BillingCreditFee", foreign_key: :original_invoice_id,
    dependent: :restrict_with_error, inverse_of: :original_invoice
  has_many :credits, class_name: "BillingDocument", foreign_key: :original_invoice_id, dependent: :restrict_with_error,
    inverse_of: :original_invoice

  validates :kind, inclusion: { in: %w[invoice credit] }
  validates :billing_issuer_id, presence: true
  validate :issuer_assigned_to_shop
  before_update :prevent_changes
  before_destroy :prevent_changes

  def validate_tenant_association?(association)
    association.name == :billing_issuer ? false : super
  end

  private
    def issuer_assigned_to_shop
      return if shop_id.blank? || billing_issuer_id.blank?
      return if BillingIssuerShop.where(shop_id: shop_id, billing_issuer_id: billing_issuer_id).exists?

      errors.add(:billing_issuer_id, :invalid)
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

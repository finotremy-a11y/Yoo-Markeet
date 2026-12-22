class BillingIssuerShop < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_issuer, optional: true
  validates :billing_issuer_id, presence: true

  def validate_tenant_association?(association)
    association.name == :billing_issuer ? false : super
  end
end

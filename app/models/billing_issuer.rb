class BillingIssuer < ApplicationRecord
  acts_as_tenant :shop

  has_many :billing_issuer_shops, dependent: :restrict_with_error
  has_many :billing_documents, dependent: :restrict_with_error

  validates :legal_reference, :legal_identity, presence: true
  validates :next_number, numericality: { only_integer: true, greater_than: 0 }
end

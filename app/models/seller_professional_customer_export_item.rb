class SellerProfessionalCustomerExportItem < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :seller_professional_customer_export, inverse_of: :items
  belongs_to :professional_customer

  validates :source_updated_at, presence: true
  validates :professional_customer_id, uniqueness: { scope: :seller_professional_customer_export_id }
  validate :records_match_shop

  private
    def records_match_shop
      if seller_professional_customer_export && seller_professional_customer_export.shop_id != shop_id
        errors.add(:seller_professional_customer_export, :invalid)
      end
      errors.add(:professional_customer, :invalid) if professional_customer && professional_customer.shop_id != shop_id
    end
end

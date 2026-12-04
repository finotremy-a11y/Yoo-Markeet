class SellerOrderExportItem < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :seller_order_export, inverse_of: :items
  belongs_to :order

  validates :order_id, uniqueness: { scope: :seller_order_export_id }
  validate :records_match_shop

  private
    def records_match_shop
      errors.add(:seller_order_export, :invalid) if seller_order_export && seller_order_export.shop_id != shop_id
      errors.add(:order, :invalid) if order && order.shop_id != shop_id
    end
end

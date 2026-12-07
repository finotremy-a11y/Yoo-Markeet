class SellerExportOutbox < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :seller_export_render_admission
  validates :dispatch_after, presence: true
end

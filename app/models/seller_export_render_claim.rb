class SellerExportRenderClaim < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :seller_export_render_admission
  belongs_to :blob, class_name: "ActiveStorage::Blob", optional: true
  validates :owner_token, :fencing_token, presence: true

  def readonly?
    persisted?
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord
  end
end

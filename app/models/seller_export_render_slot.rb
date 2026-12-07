class SellerExportRenderSlot < ApplicationRecord
  # Global infrastructure, not tenant data. Occupancy belongs to the tenant admission.
  has_one :admission, class_name: "SellerExportRenderAdmission",
    foreign_key: :seller_export_render_slot_id, inverse_of: :seller_export_render_slot

  def readonly?
    persisted?
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord
  end
end

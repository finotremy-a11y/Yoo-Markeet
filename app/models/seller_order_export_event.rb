class SellerOrderExportEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :actor, class_name: "User"

  validates :kind, inclusion: { in: %w[orders_csv orders_pdf] }

  # Bulk SQL bypasses model-level immutability.
  def readonly?
    persisted? || super
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord, "#{self.class} is immutable"
  end
end

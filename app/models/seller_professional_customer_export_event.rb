class SellerProfessionalCustomerExportEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :actor, class_name: "User"

  validates :kind, inclusion: { in: %w[professional_customers_csv professional_customers_pdf] }

  # Bulk SQL bypasses model-level immutability.
  def readonly?
    persisted? || super
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord, "#{self.class} is immutable"
  end
end

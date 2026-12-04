class SellerIndicatorExportEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :actor, class_name: "User"
  validates :kind, inclusion: { in: %w[indicators_csv_pdf] }

  def readonly?
    persisted? || super
  end

  def delete
    raise ActiveRecord::ReadOnlyRecord, "#{self.class} is immutable"
  end
end

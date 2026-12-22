class SellerBillingSyntheticExportPolicy < ApplicationPolicy
  def create?
    access = Current.shop_access
    user&.active? && access&.user&.id == user.id && access.shop.id == record.id &&
      record.closed_at.nil? && %w[exports invoice_drafts deliveries].all? { |permission| access.allows?(permission) }
  end
end

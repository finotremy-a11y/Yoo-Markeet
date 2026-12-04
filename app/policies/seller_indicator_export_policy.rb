class SellerIndicatorExportPolicy < ApplicationPolicy
  def create?
    access = Current.shop_access
    user&.active? && access&.user&.id == user.id && access.shop.id == record.id &&
      access.allows?(:exports) && SellerDashboardPolicy.new(user, record).show?
  end
end

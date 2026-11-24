class SellerDashboardPolicy < ApplicationPolicy
  def show?
    access = Current.shop_access
    user&.active? && access&.user&.id == user.id && access.shop.id == record.id
  end
end

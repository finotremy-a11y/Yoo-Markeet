class SellerOrderExportPolicy < ApplicationPolicy
  def create?
    access = Current.shop_access
    user&.active? && access&.user&.id == user.id && access.shop.id == record.id &&
      access.allows?(:exports) && access.allows?(:orders)
  end

  def show?
    create?
  end
end

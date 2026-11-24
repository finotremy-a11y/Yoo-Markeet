class ShopPostPolicy < ApplicationPolicy
  def create?
    return false unless user&.active? && record.shop && record.shop.closed_at.nil?

    access = ShopAccess.resolve(user:)
    access && access.shop.id == record.shop_id &&
      ((access.owner? && user.seller?) || (access.staff? && access.allows?("communications")))
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      access = ShopAccess.resolve(user:)
      return scope.none unless access && access.shop.closed_at.nil? &&
        ((access.owner? && user.seller?) || (access.staff? && access.allows?("communications")))

      scope.where(shop_id: access.shop.id)
    end
  end
end

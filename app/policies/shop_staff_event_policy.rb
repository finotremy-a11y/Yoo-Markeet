# Rights history (matrix line 11): shop owner only; the platform administrator view comes with increment 4.
class ShopStaffEventPolicy < ApplicationPolicy
  class Scope < ApplicationPolicy::Scope
    def resolve
      access = ShopAccess.resolve(user:)
      return scope.none unless user&.may_perform?(:manage_staff) && access&.owner?

      scope.where(shop_id: access.shop.id)
    end
  end
end

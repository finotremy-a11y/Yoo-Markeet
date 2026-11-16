class SellerOrderPolicy < ApplicationPolicy
  def show?
    user&.active? && record.shop.user_id == user.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      scope.joins(:shop).where(shops: { user_id: user.id })
    end
  end
end

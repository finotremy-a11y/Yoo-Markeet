class ShopPostPolicy < ApplicationPolicy
  def create?
    user&.active? && user.seller? && record.shop.user_id == user.id && record.shop.closed_at.nil?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.joins(:shop).where(shops: { user_id: user&.id, closed_at: nil })
    end
  end
end

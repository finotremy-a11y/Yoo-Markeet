class CartItemPolicy < ApplicationPolicy
  def create?
    owner?
  end

  def update?
    owner?
  end

  def destroy?
    owner?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.joins(:cart).where(carts: { user_id: user&.id })
    end
  end

  private
    def owner?
      user&.active? && record.cart.user_id == user.id
    end
end

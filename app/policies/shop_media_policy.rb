class ShopMediaPolicy < ApplicationPolicy
  def create?
    ShopPolicy.new(user, record.shop).update? &&
      (record.product.nil? || ProductPolicy.new(user, record.product).update?)
  end

  def show?
    create? && record.clean?
  end

  def destroy?
    create?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active? && user.seller?

      scope.joins(:shop).where(shops: { user_id: user.id, closed_at: nil })
    end
  end
end

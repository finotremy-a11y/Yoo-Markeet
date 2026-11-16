class GroupRequestPolicy < ApplicationPolicy
  def index?
    user&.active?
  end

  def create?
    user&.may_perform?(:administer_group)
  end

  def decide?
    seller_for_shop? && record.status == "pending"
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?
      return scope.where(shop_id: user.shop.id) if user.seller? && user.shop

      scope.where(requested_by_id: user.id)
    end
  end

  private
    def seller_for_shop?
      user&.active? && user.seller? && user.shop&.id == record.shop_id
    end
end

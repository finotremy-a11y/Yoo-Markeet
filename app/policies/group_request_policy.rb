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
      requested = scope.where(requested_by_id: user.id)
      owner_shop = owner_shop_id
      owner_shop && user.seller? ? requested.or(scope.where(shop_id: owner_shop)) : requested
    end
  end

  private
    def seller_for_shop?
      user&.active? && user.seller? && selected_owner?(record.shop)
    end
end

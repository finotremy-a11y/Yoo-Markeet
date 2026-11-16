class GroupPolicy < ApplicationPolicy
  def index?
    user&.active?
  end

  def show?
    return false unless user&.active?

    seller_for_shop? || ActsAsTenant.with_tenant(record.shop) do
      record.group_memberships.exists?(user_id: user.id, status: "active")
    end
  end

  def create?
    seller_for_shop? && record.shop.closed_at.nil? && user.may_perform?(:administer_group)
  end

  def update?
    return false unless user&.active? && record.status.in?(%w[forming active])

    seller_for_shop? || ActsAsTenant.with_tenant(record.shop) do
      record.group_memberships.exists?(user_id: user.id, role: %w[primary deputy], status: "active")
    end
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?
      return scope.where(shop_id: user.shop.id) if user.seller? && user.shop

      ActsAsTenant.without_tenant do
        scope.joins(:group_memberships).where(group_memberships: { user_id: user.id, status: "active" })
      end
    end
  end

  private
    def seller_for_shop?
      user&.seller? && user.shop&.id == record.shop_id
    end
end

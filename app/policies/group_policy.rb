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

    def history_details?
      return false unless user&.active?

      seller_for_shop? || ActsAsTenant.with_tenant(record.shop) do
        record.group_memberships.administrators.exists?(user_id: user.id)
      end
    end
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?
      ActsAsTenant.without_tenant do
        groups = GroupMembership.active.where(user_id: user.id).select(:group_id)
        member_groups = scope.where(id: groups)
        owner_shop = owner_shop_id
        owner_shop && user.seller? ? member_groups.or(scope.where(shop_id: owner_shop)) : member_groups
      end
    end
  end

  private
    def seller_for_shop?
      user&.seller? && selected_owner?(record.shop)
    end
end

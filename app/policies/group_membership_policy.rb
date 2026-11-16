class GroupMembershipPolicy < ApplicationPolicy
  def destroy?
    return false unless user&.active? && record.role == "member" && record.status == "active"

    (user.seller? && user.shop&.id == record.shop_id) ||
      ActsAsTenant.with_tenant(record.shop) do
        record.group.group_memberships.exists?(user_id: user.id, role: %w[primary deputy], status: "active")
      end
  end

  def leave?
    return false unless user&.active? && record.user_id == user.id && record.status == "active"
    return true if record.role == "member"

    record.role == "deputy" && ActsAsTenant.with_tenant(record.shop) do
      record.group.group_memberships.exists?(role: "primary", status: "active")
    end
  end

  def suspend?
    user&.active? && user.seller? && user.shop&.id == record.shop_id &&
      record.role.in?(%w[primary deputy]) && record.status == "active"
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      ActsAsTenant.without_tenant do
        scope.joins(:group).where(groups: {
          id: GroupMembership.active.where(user_id: user.id, role: %w[primary deputy]).select(:group_id)
        })
      end
    end
  end
end

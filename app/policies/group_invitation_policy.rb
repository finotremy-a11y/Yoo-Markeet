class GroupInvitationPolicy < ApplicationPolicy
  def show?
    return false unless user&.active? && record.recipient_email == user.email_address

    ActsAsTenant.with_tenant(record.shop) { record.usable? }
  end

  def create?
    return false unless user&.may_perform?(:administer_group)

    record.group.shop_id == user.shop&.id ||
      ActsAsTenant.with_tenant(record.shop) do
        record.group.group_memberships.exists?(user_id: user.id, role: %w[primary deputy], status: "active")
      end
  end

  def destroy?
    return false unless user&.active?

    ActsAsTenant.with_tenant(record.shop) do
      record.group.group_memberships.exists?(user_id: user.id, role: %w[primary deputy], status: "active")
    end ||
      (user.seller? && user.shop&.id == record.shop_id)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      ActsAsTenant.without_tenant do
        scope.where(group_id: GroupMembership.active.where(user_id: user.id).select(:group_id))
      end
    end
  end
end

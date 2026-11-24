class GroupDashboardPolicy < ApplicationPolicy
  def show?
    return false unless user&.active?

    ActsAsTenant.with_tenant(record.shop) do
      record.group_memberships.administrators.exists?(user_id: user.id)
    end
  end
end

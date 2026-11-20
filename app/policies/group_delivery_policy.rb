class GroupDeliveryPolicy < ApplicationPolicy
  def index?
    return false unless user&.active?
    return true if seller_for_shop?

    ActsAsTenant.with_tenant(record.shop) do
      record.group.active? && record.group.group_memberships.exists?(user_id: user.id, status: "active")
    end
  end

  def show?
    return false unless user&.active?
    return true if seller_for_shop?

    ActsAsTenant.with_tenant(record.shop) do
      record.status.in?(%w[confirmed closed]) && record.group.active? &&
        record.group.group_memberships.exists?(user_id: user.id, status: "active")
    end
  end

  def create?
    user&.active? && seller_for_shop? && record.shop.closed_at.nil? &&
      user.may_perform?(:administer_group)
  end

  def propose?
    create? && record.status == "confirmed"
  end

  def withdraw?
    create?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?
      ActsAsTenant.without_tenant do
        memberships = GroupMembership.where(user_id: user.id, status: "active").select(:group_id)
        groups = Group.where(id: memberships, status: "active").select(:id)
        member_deliveries = scope.where(group_id: groups, status: %w[confirmed closed])
        seller_shop = if user.seller? && user.shop
          user.shop.id
        else
          staff_shop_id("deliveries")
        end
        seller_deliveries = seller_shop ? scope.where(shop_id: seller_shop) : scope.none
        seller_deliveries.or(member_deliveries)
      end
    end
  end

  private
    def seller_for_shop?
      owner_for_shop? || staff_permission?(record.shop, "deliveries")
    end

    def owner_for_shop?
      user&.seller? && user.shop&.id == record.shop_id
    end
end

class WeeklyOfferPolicy < ApplicationPolicy
  def show?
    return false unless user&.active?
    return true if seller_for_shop?
    return false unless record.status.in?(%w[published closed])

    ActsAsTenant.with_tenant(record.shop) do
      record.weekly_offer_targets.joins(group: :group_memberships).exists?(
        groups: { status: "active" }, group_memberships: { user_id: user.id, status: "active" }
      )
    end
  end

  def seller_show?
    user&.active? && seller_for_shop?
  end

  def create?
    seller_for_shop? && user.may_perform?(:administer_group) && record.shop.closed_at.nil?
  end

  def update?
    create? && record.draft?
  end

  def preview?
    update?
  end

  def publish?
    create?
  end

  def close?
    create? && record.published?
  end

  def share?
    user&.active? && user.seller? && selected_owner?(record.shop)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      ActsAsTenant.without_tenant do
        member_ids = WeeklyOfferTarget.joins(group: :group_memberships)
          .where(groups: { status: "active" }, group_memberships: { user_id: user.id, status: "active" })
          .select(:weekly_offer_id)
        member_offers = scope.where(id: member_ids, status: %w[published closed])
        seller_offers = user.seller? && owner_shop_id ? scope.where(shop_id: owner_shop_id) : scope.none
        staff_shop = staff_shop_id("group_offers")
        seller_offers = seller_offers.or(scope.where(shop_id: staff_shop)) if staff_shop
        seller_offers.or(member_offers)
      end
    end
  end

  private
    def seller_for_shop?
      return true if user&.seller? && selected_owner?(record.shop)

      access = ShopAccess.resolve(user:)
      access&.staff? && access.shop.id == record.shop_id && access.allows?("group_offers")
    end
end

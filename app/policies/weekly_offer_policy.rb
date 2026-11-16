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

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      ActsAsTenant.without_tenant do
        member_ids = WeeklyOfferTarget.joins(group: :group_memberships)
          .where(groups: { status: "active" }, group_memberships: { user_id: user.id, status: "active" })
          .select(:weekly_offer_id)
        member_offers = scope.where(id: member_ids, status: %w[published closed])
        if user.seller? && user.shop
          scope.where(shop_id: user.shop.id).or(member_offers)
        else
          member_offers
        end
      end
    end
  end

  private
    def seller_for_shop?
      user&.seller? && user.shop&.id == record.shop_id
    end
end

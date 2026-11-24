class ProductModerationReviewPolicy < ApplicationPolicy
  def index?
    platform_admin?
  end

  def show?
    platform_admin? || (user&.active? && user.seller? && selected_owner?(record.shop) && record.shop.closed_at.nil?) ||
      staff_permission?(record.shop, :catalog)
  end

  def create?
    (user&.active? && user.seller? && selected_owner?(record.shop) && record.shop.closed_at.nil?) ||
      staff_permission?(record.shop, :catalog)
  end

  def provide_information?
    show? && !platform_admin?
  end

  def manage?
    platform_admin? && record.shop.user_id != user.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.all
      elsif (shop_id = staff_shop_id(:catalog))
        scope.where(shop_id:)
      else
        scope.where(shop_id: owner_shop_id)
      end
    end
  end

  private
    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end
end

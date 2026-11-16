class ProductModerationReviewPolicy < ApplicationPolicy
  def index?
    platform_admin?
  end

  def show?
    platform_admin? || (user&.active? && user.seller? && record.seller_id == user.id && record.shop.closed_at.nil?)
  end

  def create?
    user&.active? && user.seller? && record.shop.user_id == user.id && record.shop.closed_at.nil?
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
      else
        scope.where(seller_id: user&.id)
      end
    end
  end

  private
    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end
end

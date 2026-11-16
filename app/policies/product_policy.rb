class ProductPolicy < ApplicationPolicy
  def index?
    platform_admin?
  end

  def show?
    platform_admin?
  end

  def moderate?
    platform_admin? && record.shop.user_id != user.id
  end

  def create?
    owner?
  end

  def update?
    owner?
  end

  def publish?
    owner?
  end

  def unpublish?
    owner?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.all
      else
        scope.joins(:shop).where(shops: { user_id: user&.id, closed_at: nil })
      end
    end
  end

  private
    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end

    def owner?
      user&.active? && user.seller? && record.shop.user_id == user.id && record.shop.closed_at.nil?
    end
end

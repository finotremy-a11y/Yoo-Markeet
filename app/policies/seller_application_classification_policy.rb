class SellerApplicationClassificationPolicy < ApplicationPolicy
  def index?
    platform_admin?
  end

  def create?
    platform_admin?
  end

  def update?
    platform_admin?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?

      scope.all
    end
  end

  private
    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end
end

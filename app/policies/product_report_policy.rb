class ProductReportPolicy < ApplicationPolicy
  def create?
    user&.active? && record.reporter_id == user.id
  end

  def index?
    platform_admin?
  end

  def show?
    platform_admin?
  end

  def close?
    platform_admin?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.all
      else
        scope.none
      end
    end
  end

  private
    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end
end

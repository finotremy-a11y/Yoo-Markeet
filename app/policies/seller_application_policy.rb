class SellerApplicationPolicy < ApplicationPolicy
  def index?
    platform_admin?
  end

  def show?
    owner? || platform_admin?
  end

  def create?
    user&.may_perform?(:apply_as_seller) && !user.platform_admin? && !user.seller? && !SellerApplication.exists?(user_id: user.id)
  end

  def update?
    owner? && (record.draft? || record.changes_requested? || record.rejected?)
  end

  def submit?
    update?
  end

  def access?
    platform_admin?
  end

  def request_information?
    platform_admin? && record.under_review? && record.user_id != user.id
  end

  def accept?
    request_information?
  end

  def reject?
    request_information?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.all
      else
        scope.where(user_id: user&.id)
      end
    end
  end

  private
    def owner?
      user && record.user_id == user.id && user.active?
    end

    def platform_admin?
      user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
    end
end

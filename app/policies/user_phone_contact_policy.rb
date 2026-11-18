class UserPhoneContactPolicy < ApplicationPolicy
  def show?
    user&.active? && user.email_verified? && record.user_id == user.id
  end

  alias_method :update?, :show?
end

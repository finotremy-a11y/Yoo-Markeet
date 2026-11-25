class PlatformDashboardPolicy < ApplicationPolicy
  def show?
    RetentionHold.authorize!(user)
    true
  rescue SecurityError
    false
  end
end

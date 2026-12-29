class BuyerDashboardPolicy < ApplicationPolicy
  def show?
    user&.active?
  end
end

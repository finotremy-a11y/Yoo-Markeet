class ProfessionalCustomerPolicy < ApplicationPolicy
  def create?
    owner?
  end

  def show?
    owner?
  end

  def update?
    owner?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active? && user.seller?

      scope.joins(:shop).where(shops: { user_id: user.id, closed_at: nil })
    end
  end

  private
    def owner?
      user&.active? && user.seller? && record.shop.user_id == user.id && record.shop.closed_at.nil?
    end
end

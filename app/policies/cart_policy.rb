class CartPolicy < ApplicationPolicy
  def show?
    owner?
  end

  def update?
    owner?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.where(user_id: user&.id)
    end
  end

  private
    def owner?
      user&.active? && record.user_id == user.id
    end
end

class OrderPolicy < ApplicationPolicy
  def show?
    user&.active? && record.user_id == user.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      scope.where(user_id: user.id)
    end
  end
end

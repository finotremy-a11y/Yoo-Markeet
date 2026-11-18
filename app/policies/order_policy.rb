class OrderPolicy < ApplicationPolicy
  def show?
    user&.personal_history_access? && record.user_id == user.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.personal_history_access?

      scope.where(user_id: user.id)
    end
  end
end

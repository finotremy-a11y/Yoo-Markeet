class OrderNotificationPolicy < ApplicationPolicy
  def show?
    user&.personal_history_access? && record.recipient_id == user.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.personal_history_access?

      scope.where(recipient_id: user.id)
    end
  end
end

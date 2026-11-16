class OrderNotificationPolicy < ApplicationPolicy
  def show?
    user&.active? && record.recipient_id == user.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.active?

      scope.where(recipient_id: user.id)
    end
  end
end

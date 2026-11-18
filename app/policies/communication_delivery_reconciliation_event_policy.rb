class CommunicationDeliveryReconciliationEventPolicy < ApplicationPolicy
  def index?
    platform_operator?
  end

  def create?
    platform_operator?
  end

  class RecipientScope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless CommunicationDeliveryReconciliationEventPolicy.new(user, nil).index?

      return scope if scope.is_a?(ActiveRecord::Relation) && NotificationEmailSource::FAMILIES.value?(scope.klass.name)

      scope.where(channel: "email", status: "unknown",
        communication_id: Communication.where(status: "confirmed").select(:id))
    end
  end

  private
    def platform_operator?
      return false unless user&.active?

      RetentionHold.authorize!(user)
      true
    rescue SecurityError
      false
    end
end

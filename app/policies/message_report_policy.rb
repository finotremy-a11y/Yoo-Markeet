class MessageReportPolicy < ApplicationPolicy
  def create?
    return false unless user&.active? && record.message&.status == "published"
    return false unless MessagePolicy.new(user, record.message).show?

    conversation = record.message.conversation
    if conversation.scope_kind == "group"
      conversation.shop.user_id == user.id || ActsAsTenant.with_tenant(conversation.shop) do
        conversation.group.group_memberships.active.exists?(user_id: user.id)
      end
    else
      conversation.conversation_participants.exists?(user_id: user.id, revoked_at: nil)
    end
  end

  def show?
    CommunicationModerationEventPolicy.new(user, nil).administrator?
  end

  alias_method :update?, :show?

  class Scope < ApplicationPolicy::Scope
    def resolve
      CommunicationModerationEventPolicy.new(user, nil).administrator? ? scope.all : scope.none
    end
  end
end

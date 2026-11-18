class ConversationPolicy < ApplicationPolicy
  def index?
    user&.personal_history_access?
  end

  def show?
    return false unless user&.personal_history_access?
    return user.moderation_review_conversation?(record) if user.moderation_suspended?
    return true if user.platform_admin?

    participant?
  end

  def participant?
    return false unless user&.personal_history_access?

    if record.scope_kind == "group"
      return true if record.shop.user_id == user.id

      ActsAsTenant.with_tenant(record.shop) do
        record.group.status.in?(%w[active suspended]) &&
          record.group.group_memberships.exists?(user_id: user.id, status: "active")
      end
    else
      record.conversation_participants.exists?(user_id: user.id, revoked_at: nil)
    end
  end

  def create?
    user&.active? && user.email_verified?
  end

  def update?
    show? && participant? && (user.email_verified? || user.moderation_review_conversation?(record)) && record.status == "open" &&
      (record.scope_kind != "group" || record.group.active?) &&
      (record.shop.nil? || record.shop.closed_at.nil?)
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.personal_history_access?
      if user.moderation_suspended?
        return scope.where(scope_kind: "support", id: ModerationReviewRequest.where(requested_by_id: user.id).select(:conversation_id))
      end
      return scope.all if CommunicationModerationEventPolicy.new(user, nil).administrator?

      ActsAsTenant.without_tenant do
        personal = scope.where(id: ConversationParticipant.where(user_id: user.id, revoked_at: nil).select(:conversation_id))
          .where.not(scope_kind: "group")
        groups = GroupMembership.where(user_id: user.id, status: "active").select(:group_id)
        readable_groups = Group.where(id: groups, status: %w[active suspended]).select(:id)
        group_threads = scope.where(scope_kind: "group", group_id: readable_groups)
        owned_shops = Shop.where(user_id: user.id).select(:id)
        personal.or(group_threads).or(scope.where(scope_kind: "group", shop_id: owned_shops))
      end
    end
  end
end

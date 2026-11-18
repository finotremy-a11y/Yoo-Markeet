class CommunicationModerationEventPolicy < ApplicationPolicy
  def index?
    user&.personal_history_access?
  end

  def show?
    administrator? || record.reviewable_by?(user)
  end

  def create?
    administrator?
  end

  def review?
    user&.personal_history_access? && record.reviewable_by?(user)
  end

  def administrator?
    return false unless user&.active? && user.platform_admin?

    RetentionHold.authorize!(user)
    true
  rescue SecurityError
    false
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none unless user&.personal_history_access?
      return scope.all if CommunicationModerationEventPolicy.new(user, nil).administrator?

      ActsAsTenant.without_tenant do
        group_ids = GroupMembership.where(user_id: user.id, status: "active", role: %w[primary deputy]).select(:group_id)
        shop_ids = Shop.where(user_id: user.id).select(:id)
        groups = Group.where(id: group_ids).or(Group.where(shop_id: shop_ids)).select(:id)
        scope.where(subject_user_id: user.id)
          .or(scope.where(message_id: Message.where(author_id: user.id).select(:id)))
          .or(scope.where(message_report_id: MessageReport.where(reported_by_id: user.id).select(:id)))
          .or(scope.where(group_id: groups))
      end
    end
  end
end

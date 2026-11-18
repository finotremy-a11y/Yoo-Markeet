class MessagePolicy < ApplicationPolicy
  def show?
    self.class::Scope.new(user, Message.where(id: record.id)).resolve.exists?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      conversations = ConversationPolicy::Scope.new(user, Conversation.all).resolve
      visible = scope.where(conversation_id: conversations.select(:id))
      return visible if user&.active? && user.platform_admin?

      published = visible.where(status: "published")
      # Only the current active membership period grants access, never a previous admission.
      group_period = <<~SQL.squish
        EXISTS (
          SELECT 1 FROM conversations c
          JOIN group_memberships gm ON gm.group_id = c.group_id AND gm.shop_id = c.shop_id
          WHERE c.id = messages.conversation_id AND gm.user_id = :user_id
            AND gm.status = 'active' AND messages.published_at >= gm.joined_at
        )
      SQL
      non_group = Conversation.where.not(scope_kind: "group").select(:id)
      owned = Conversation.joins(:shop).where(shops: { user_id: user&.id }).select(:id)
      readable = published.where(conversation_id: non_group).or(published.where(conversation_id: owned))
        .or(published.where(group_period, user_id: user&.id))
      readable.or(visible.where(author_id: user&.id, published_at: nil).where.not(status: "hidden"))
    end
  end
end

class ConversationWorkflow
  class InvalidAction < StandardError; end

  def self.create!(actor:, scope_kind:, subject:, recipient: nil, group: nil, shop: nil, order: nil, access_reason: nil)
    Conversation.transaction do
      lock_actor!(actor)
      raise Pundit::NotAuthorizedError unless actor.email_verified?

      shop = Shop.lock.find(shop.id) if shop
      group = ActsAsTenant.with_tenant(shop) { Group.lock.find(group.id) } if group && shop
      case scope_kind
      when "group"
        raise InvalidAction unless shop && group&.active?
        candidate = Conversation.new(scope_kind:, shop:, group:, created_by: actor, subject:)
        raise Pundit::NotAuthorizedError unless ConversationPolicy.new(actor, candidate).participant?
        existing = Conversation.find_by(group_id: group.id)
        if existing
          ConversationAccess.authorize!(actor:, conversation: existing, reason: access_reason)
          next existing
        end
      when "shop"
        raise InvalidAction unless shop && !shop.closed_at?
        access = ShopAccess.resolve(user: actor)
        staff = access&.staff? && access.shop.id == shop.id && access.allows?("messaging")
        recipient = User.find(shop.user_id) unless actor.id == shop.user_id || staff
        raise InvalidAction unless recipient&.active? && recipient.id != actor.id
        if order
          raise Pundit::NotAuthorizedError unless order.shop_id == shop.id &&
            [ actor.id, recipient.id ].include?(order.user_id) &&
            (staff || [ actor.id, recipient.id ].include?(shop.user_id))
        end
      when "support"
        recipient = actor.platform_admin? ? recipient : User.find_by(platform_admin: true)
      when "direct"
        raise InvalidAction if shop || group || order
      else
        raise InvalidAction
      end
      unless scope_kind == "group"
        raise InvalidAction unless recipient&.active? && recipient.id != actor.id
        raise InvalidAction if scope_kind == "support" && !actor.platform_admin? && !recipient.platform_admin?
      end
      conversation = Conversation.create!(scope_kind:, subject:, created_by: actor, shop:, group:, order:)
      participants = scope_kind == "shop" && staff ? [ User.find(shop.user_id), recipient ] : [ actor, recipient ]
      participants.compact.uniq.each do |user|
        conversation.conversation_participants.create!(user:, joined_at: Time.current)
      end
      ConversationAccess.authorize!(actor:, conversation:, reason: access_reason)
      conversation
    end
  end

  def self.close!(actor:, conversation:, access_reason: nil)
    Conversation.transaction do
      lock_actor!(actor, conversation:)
      conversation.lock!
      ConversationAccess.authorize!(actor:, conversation:, reason: access_reason)
      raise InvalidAction unless conversation.scope_kind == "support"
      raise InvalidAction if ModerationReviewRequest.exists?(conversation:)

      conversation.update!(status: "closed", closed_at: Time.current, revision: conversation.revision + 1) if conversation.status == "open"
      conversation
    end
  end

  def self.lock_actor!(actor, conversation: nil, track_activity: true)
    actor.lock!("FOR NO KEY UPDATE")
    session = Session.lock.find_by(id: Current.session&.id, user_id: actor.id)
    allowed = actor.active? || (session&.restricted? && actor.moderation_review_conversation?(conversation))
    raise Pundit::NotAuthorizedError unless allowed && session&.resume!(track_activity:)
  end
end

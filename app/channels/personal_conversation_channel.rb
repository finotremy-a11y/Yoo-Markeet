class PersonalConversationChannel < ApplicationCable::Channel
  def subscribed
    return reject unless Rails.configuration.x.shop_conversation_cable_enabled
    return reject unless params[:conversation_id].to_s.match?(/\A[1-9]\d{0,18}\z/)

    @conversation_id = params[:conversation_id].to_i
    return reject if @conversation_id > 9_223_372_036_854_775_807
    return reject unless authorized?(capture_stream: true)

    stream_for @stream_key do
      deliver_refresh
    end
  end

  def self.broadcast_message(message)
    conversation = message.conversation
    return unless conversation.scope_kind.in?(%w[direct group support])

    ActsAsTenant.without_tenant do
      if conversation.scope_kind == "group"
        broadcast_group_message(conversation, message)
      else
        recipients = conversation.conversation_participants.where(revoked_at: nil)
        recipients = recipients.where(user_id: message.author_id) if message.published_at.nil?
        recipients.pluck(:user_id).each { |user_id| broadcast_to([ conversation.id, user_id ], { type: "refresh" }) }
      end
    end
  end

  def self.group_membership_key(conversation_id, membership)
    [ conversation_id, membership.user_id, membership.id, membership.joined_at.utc.iso8601(6) ]
  end

  def self.broadcast_group_message(conversation, message)
    memberships = GroupMembership.where(group_id: conversation.group_id, shop_id: conversation.shop_id, status: "active")
    memberships = if message.published_at
      memberships.where("joined_at <= ?", message.published_at)
    else
      memberships.where(user_id: message.author_id)
    end
    memberships.find_each { |membership| broadcast_to(group_membership_key(conversation.id, membership), { type: "refresh" }) }
    if message.published_at || conversation.shop.user_id == message.author_id
      broadcast_to([ conversation.id, conversation.shop.user_id, "owner" ], { type: "refresh" })
    end
  end
  private_class_method :broadcast_group_message

  private
    def deliver_refresh
      if Rails.configuration.x.shop_conversation_cable_enabled && authorized?
        transmit({ type: "refresh" })
      else
        stop_all_streams
        connection.close
      end
    end

    def authorized?(capture_stream: false)
      ShopSelection.with_context_lock(connection.current_session_id) do
        session = Session.includes(:user).find_by(id: connection.current_session_id, user_id: current_user.id)
        next false unless session && !session.user.platform_admin?

        Current.set(session:, shop_access: nil, shop_context_snapshot: nil) do
          ActsAsTenant.without_tenant do
            Conversation.transaction do
              actor = session.user
              conversation = ConversationPolicy::Scope.new(actor, Conversation.where(scope_kind: %w[direct group support]))
                .resolve.find_by(id: @conversation_id)
              next false unless conversation

              ConversationWorkflow.lock_actor!(actor, conversation:, track_activity: false)
              MessageWorkflow.lock_context!(conversation)
              next false unless ConversationPolicy::Scope.new(actor, Conversation.where(id: conversation.id))
                .resolve.exists? && ConversationPolicy.new(actor, conversation).show?

              stream = stream_for_conversation(conversation, actor)
              next false unless stream
              @stream_key = stream if capture_stream
              @stream_key == stream
            end
          end
        end
      end
    rescue Pundit::NotAuthorizedError, ActiveRecord::RecordNotFound
      false
    end

    def stream_for_conversation(conversation, actor)
      return [ conversation.id, actor.id ] unless conversation.scope_kind == "group"

      access = ShopAccess.resolve(user: actor)
      if access&.owner? && access.shop.id == conversation.shop_id
        [ conversation.id, actor.id, "owner" ]
      else
        membership = GroupMembership.find_by(group_id: conversation.group_id, shop_id: conversation.shop_id,
          user_id: actor.id, status: "active")
        self.class.group_membership_key(conversation.id, membership) if membership
      end
    end
end

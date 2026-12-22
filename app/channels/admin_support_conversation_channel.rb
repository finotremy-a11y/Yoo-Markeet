class AdminSupportConversationChannel < ApplicationCable::Channel
  def subscribed
    return reject unless AdminSupportRealtimeGrant.enabled?
    return reject unless params[:conversation_id].to_s.match?(/\A[1-9]\d{0,18}\z/)

    @conversation_id = params[:conversation_id].to_i
    return reject if @conversation_id > 9_223_372_036_854_775_807
    return reject unless with_authorized_grant { |grant| @stream_key = stream_key(grant) }

    stream_for @stream_key do
      deliver_refresh
    end
  end

  def self.broadcast_message(message)
    return unless AdminSupportRealtimeGrant.enabled? && message.conversation.scope_kind == "support"

    AdminSupportRealtimeGrant.where(conversation_id: message.conversation_id).where("expires_at > ?", Time.current)
      .find_each do |grant|
        broadcast_to([ grant.conversation_id, grant.session_id, grant.generation ], { type: "refresh" })
      end
  end

  private
    def deliver_refresh
      authorized = with_authorized_grant do |grant|
        next false unless @stream_key == stream_key(grant)

        transmit({ type: "refresh" })
        true
      end
      return if authorized

      stop_all_streams
      connection.close
    end

    def with_authorized_grant
      return false unless AdminSupportRealtimeGrant.enabled?

      User.transaction do
        actor = User.lock("FOR NO KEY UPDATE").find_by(id: current_user.id)
        next false unless actor

        session = Session.lock.find_by(id: connection.current_session_id, user_id: actor.id)
        next false unless session

        Current.set(session:, shop_access: nil, shop_context_snapshot: nil) do
          ActsAsTenant.without_tenant do
            RetentionHold.authorize!(actor)
            conversation = Conversation.lock.find_by(id: @conversation_id, scope_kind: "support")
            next false unless conversation && ConversationPolicy.new(actor, conversation).show?

            grant = AdminSupportRealtimeGrant.lock.find_by(session:, conversation:)
            next false unless grant && grant.generation == session.admin_moderation_generation &&
              grant.expires_at > Time.current

            yield grant
          end
        end
      end
    rescue SecurityError, ActiveRecord::RecordNotFound
      false
    rescue ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished
      Rails.logger.error("admin_support_realtime.authorization_unavailable")
      false
    end

    def stream_key(grant)
      [ grant.conversation_id, grant.session_id, grant.generation ]
    end
end

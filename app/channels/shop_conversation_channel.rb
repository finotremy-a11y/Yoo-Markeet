class ShopConversationChannel < ApplicationCable::Channel
  def subscribed
    return reject unless Rails.configuration.x.shop_conversation_cable_enabled
    return reject unless params[:conversation_id].to_s.match?(/\A[1-9]\d{0,18}\z/)

    @conversation_id = params[:conversation_id].to_i
    return reject if @conversation_id > 9_223_372_036_854_775_807
    return reject unless authorized?

    stream_for @conversation_id do
      deliver_refresh
    end
  end

  private
    def deliver_refresh
      if Rails.configuration.x.shop_conversation_cable_enabled && authorized?
        transmit({ type: "refresh" })
      else
        stop_all_streams
        connection.close
      end
    end

    def authorized?
      ShopSelection.with_context_lock(connection.current_session_id) do
        session = Session.includes(:user).find_by(id: connection.current_session_id, user_id: current_user.id)
        next false unless session && !session.user.platform_admin?

        Current.set(session:, shop_access: nil, shop_context_snapshot: nil) do
          ActsAsTenant.without_tenant do
            Conversation.transaction do
              actor = session.user
              conversation = ConversationPolicy::Scope.new(actor, Conversation.where(scope_kind: "shop"))
                .resolve.find_by(id: @conversation_id)
              next false unless conversation

              ConversationWorkflow.lock_actor!(actor, conversation:, track_activity: false)
              MessageWorkflow.lock_context!(conversation)
              ConversationPolicy::Scope.new(actor, Conversation.where(id: conversation.id, scope_kind: "shop"))
                .resolve.exists? && ConversationPolicy.new(actor, conversation).show?
            end
          end
        end
      end
    rescue Pundit::NotAuthorizedError, ActiveRecord::RecordNotFound
      false
    end
end

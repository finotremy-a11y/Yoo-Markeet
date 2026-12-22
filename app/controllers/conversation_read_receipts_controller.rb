class ConversationReadReceiptsController < ApplicationController
  include ModerationAccess
  around_action :without_tenant
  around_action :with_shop_context_guard

  def create
    unless Rails.configuration.x.message_visibility_read_mode == "visible"
      skip_authorization
      response.headers["Cache-Control"] = "no-store"
      return head :service_unavailable
    end

    ids = params[:message_ids]
    unless ids.is_a?(Array) && ids.size.between?(1, 20) &&
        ids.all? { |id| id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && id.to_i <= 9_223_372_036_854_775_807 }
      raise ActionController::BadRequest, "Invalid message identifiers"
    end
    ids = ids.map(&:to_i).uniq
    conversation = policy_scope(Conversation).find(params[:conversation_id])
    Conversation.transaction do
      ConversationWorkflow.lock_actor!(Current.user, conversation:, track_activity: false)
      MessageWorkflow.lock_context!(conversation)
      authorize conversation, :show?
      ConversationAccess.authorize!(actor: Current.user, conversation:, reason: moderation_access_reason)
      messages = policy_scope(Message).where(conversation_id: conversation.id, id: ids)
      return head :conflict unless messages.count == ids.size

      sources = MessageNotification.where(recipient_id: Current.user.id, app_status: "delivered", message_id: ids)
      notices = PersonalNotification.where(user_id: Current.user.id, message_notification_id: sources.select(:id))
      return head :conflict unless sources.count == ids.size && notices.count == ids.size

      notices.where(read_at: nil).update_all(read_at: Time.current, updated_at: Time.current)
    end
    response.headers["Cache-Control"] = "no-store"
    head :no_content
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def request_authentication
      head :unauthorized
    end

    def render_forbidden
      head :forbidden
    end

    def track_session_activity?
      false
    end
end

class AdminSupportRealtimeGrantsController < ApplicationController
  include ModerationAccess
  around_action :without_tenant

  def create
    unless AdminSupportRealtimeGrant.enabled?
      skip_authorization
      response.headers["Cache-Control"] = "no-store"
      return head :service_unavailable
    end

    User.transaction do
      actor = User.lock("FOR NO KEY UPDATE").find(Current.user.id)
      current_session = Session.lock.find_by!(id: Current.session.id, user_id: actor.id)
      Current.session = current_session
      RetentionHold.authorize!(actor)
      conversation = Conversation.lock.find_by!(id: params[:conversation_id], scope_kind: "support")
      authorize conversation, :show?
      reason = moderation_access_reason
      raise Pundit::NotAuthorizedError unless reason

      ConversationAccess.authorize!(actor:, conversation:, reason:)
      expires_at = Time.at(session[:moderation_admin_access].fetch("expires_at")).utc
      grant = AdminSupportRealtimeGrant.lock.find_or_initialize_by(session: current_session, conversation:)
      grant.update!(generation: current_session.admin_moderation_generation, expires_at:)
    end
    response.headers["Cache-Control"] = "no-store"
    head :no_content
  rescue SecurityError
    head :forbidden
  rescue ActiveRecord::StatementInvalid, ActiveRecord::ConnectionNotEstablished
    Rails.logger.error("admin_support_realtime.grant_unavailable")
    head :service_unavailable
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def track_session_activity?
      false
    end

    def request_authentication
      head :unauthorized
    end

    def render_forbidden
      head :forbidden
    end
end

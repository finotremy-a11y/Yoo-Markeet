class MessageAttachmentsController < ApplicationController
  include ModerationAccess
  around_action :without_tenant

  def show
    attachment = MessageAttachment.where(message_id: policy_scope(Message).select(:id))
      .includes(:blob, message: :conversation).find(params[:id])
    message = attachment.message
    Message.transaction do
      ConversationWorkflow.lock_actor!(Current.user, conversation: message.conversation)
      MessageWorkflow.lock_context!(message.conversation)
      authorize message, :show?, policy_class: MessagePolicy
      ConversationAccess.authorize!(actor: Current.user, conversation: message.conversation, reason: moderation_access_reason)
      attachment.reload
      visible = message.reload.status == "published" || Current.user.platform_admin?
      raise Pundit::NotAuthorizedError unless visible && attachment.clean? && attachment.blob

      if Current.user.platform_admin?
        PlatformAdminAccessLog.record_access!(actor: Current.user, subject: attachment, reason: moderation_access_reason)
      end
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      send_data attachment.blob.download,
        filename: attachment.blob.filename.sanitized,
        type: attachment.blob.content_type,
        disposition: "attachment"
    end
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

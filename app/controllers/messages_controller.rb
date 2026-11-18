class MessagesController < ApplicationController
  include ModerationAccess
  around_action :without_tenant

  def create
    conversation = policy_scope(Conversation).find(params[:conversation_id])
    authorize conversation, :update?
    values = params.require(:message).permit(:body, :idempotency_key, uploads: [])
    MessageWorkflow.publish!(actor: Current.user, conversation:, body: values[:body],
      idempotency_key: values[:idempotency_key], uploads: Array(values[:uploads]).reject(&:blank?),
      access_reason: moderation_access_reason)
    redirect_to conversation_path(conversation), notice: t("messaging.saved")
  rescue MessageWorkflow::InvalidAction, MessageAttachmentUpload::InvalidUpload, MessageAttachmentUpload::LimitReached, ActiveRecord::RecordInvalid
    redirect_to conversation_path(conversation), alert: t("messaging.invalid")
  end

  def update
    message = policy_scope(Message).find(params[:id])
    authorize message, :show?
    MessageWorkflow.confirm_text_only!(actor: Current.user, message:, access_reason: moderation_access_reason)
    redirect_to conversation_path(message.conversation), notice: t("messaging.saved")
  rescue MessageWorkflow::InvalidAction, ActiveRecord::RecordInvalid
    redirect_to conversation_path(message.conversation), alert: t("messaging.invalid")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

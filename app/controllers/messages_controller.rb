class MessagesController < ApplicationController
  include ModerationAccess
  around_action :without_tenant
  around_action :with_shop_message_context

  def create
    conversation = policy_scope(Conversation).find(params[:conversation_id])
    authorize conversation, :update?
    values = params.require(:message).permit(:body, :idempotency_key, :shop_sender_first_name, uploads: [])
    MessageWorkflow.publish!(actor: Current.user, conversation:, body: values[:body],
      idempotency_key: values[:idempotency_key], uploads: Array(values[:uploads]).reject(&:blank?),
      access_reason: moderation_access_reason, shop_sender_first_name: values[:shop_sender_first_name])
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
    def with_shop_message_context
      conversation = if action_name == "create"
        Conversation.includes(:shop).find_by(id: params[:conversation_id])
      else
        Message.includes(conversation: :shop).find_by(id: params[:id])&.conversation
      end
      access = ShopAccess.for(user: Current.user, shop: conversation&.shop)
      if conversation&.scope_kind == "shop" && access
        with_shop_context_guard { yield }
      else
        yield
      end
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

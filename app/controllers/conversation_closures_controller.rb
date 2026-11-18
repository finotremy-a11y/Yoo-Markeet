class ConversationClosuresController < ApplicationController
  include ModerationAccess
  around_action :without_tenant

  def create
    conversation = policy_scope(Conversation).find(params[:conversation_id])
    authorize conversation, :show?
    ConversationWorkflow.close!(actor: Current.user, conversation:, access_reason: moderation_access_reason)
    redirect_to conversation_path(conversation), notice: t("messaging.closed")
  rescue ConversationWorkflow::InvalidAction
    redirect_to conversation_path(conversation), alert: t("messaging.invalid")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

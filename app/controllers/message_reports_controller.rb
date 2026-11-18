class MessageReportsController < ApplicationController
  around_action :without_tenant
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { head :too_many_requests }

  def create
    message = policy_scope(Message).find(params[:message_id])
    authorize MessageReport.new(message:), :create?
    CommunicationModeration.report!(actor: Current.user, message:, reason: params.require(:message_report).permit(:reason)[:reason])
    redirect_to conversation_path(message.conversation), notice: t("communication_moderation.reported")
  rescue ActiveRecord::RecordInvalid
    redirect_to conversation_path(message.conversation), alert: t("communication_moderation.invalid")
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

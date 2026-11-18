module Admin
  class MessageReportsController < ApplicationController
    include ModerationAccess
    around_action :without_tenant

    def index
      authorize MessageReport.new, :show?
      reports = policy_scope(MessageReport).order(created_at: :desc, id: :desc)
      @pagy, @reports = pagy(:offset, moderation_access_reason ? reports : reports.none)
      @reports.each { |report| audit!(report) }
      response.headers["Cache-Control"] = "private, no-store"
    end

    def show
      @report = policy_scope(MessageReport).includes(message: :conversation).find(params[:id])
      authorize @report
      audit!(@report)
      ConversationAccess.authorize!(actor: Current.user, conversation: @report.message.conversation, reason: moderation_access_reason)
      response.headers["Cache-Control"] = "private, no-store"
    end

    def update
      report = policy_scope(MessageReport).find(params[:id])
      authorize report
      audit!(report)
      CommunicationModeration.decide!(actor: Current.user, target: report, action: params[:moderation_action],
        reason: params[:reason], access_reason: moderation_access_reason)
      redirect_to admin_message_report_path(report), notice: t("communication_moderation.updated")
    rescue CommunicationModeration::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to admin_message_report_path(report), alert: t("communication_moderation.invalid")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end

      def audit!(record)
        RetentionHold.authorize!(Current.user)
        log_moderation_access!(record)
      rescue SecurityError
        raise Pundit::NotAuthorizedError
      end
  end
end

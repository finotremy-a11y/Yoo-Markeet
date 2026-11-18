module Admin
  class CommunicationDeliveriesController < ApplicationController
    include ModerationAccess
    around_action :without_tenant
    rate_limit to: 12, within: 3.minutes, only: :reconcile,
      with: -> { redirect_to admin_communication_deliveries_path, alert: t("communication_delivery_operations.rate_limited") }

    def index
      authorize CommunicationDeliveryReconciliationEvent, :index?
      deliveries = policy_scope(CommunicationRecipient,
        policy_scope_class: CommunicationDeliveryReconciliationEventPolicy::RecipientScope)
        .includes(:communication).order(:updated_at, :id)
      @pagy, @deliveries = pagy(:offset, moderation_access_reason ? deliveries : deliveries.none)
      @deliveries.each { |delivery| log_moderation_access!(delivery) }
      response.headers["Cache-Control"] = "private, no-store"
    end

    def access
      authorize CommunicationDeliveryReconciliationEvent, :index?
      redirect_to admin_communication_deliveries_path,
        alert: (t("communication_delivery_operations.reason_required") unless grant_moderation_access)
    end

    def reconcile
      @delivery = policy_scope(CommunicationRecipient,
        policy_scope_class: CommunicationDeliveryReconciliationEventPolicy::RecipientScope).find(params[:id])
      authorize CommunicationDeliveryReconciliationEvent, :create?
      raise Pundit::NotAuthorizedError unless moderation_access_reason

      CommunicationDeliveryReconciliation.call(actor: Current.user, recipient: @delivery,
        action: params[:action_kind], reason: params[:reason], access_reason: moderation_access_reason)
      redirect_to admin_communication_deliveries_path, notice: t("communication_delivery_operations.reconciled")
    rescue CommunicationDeliveryReconciliation::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to admin_communication_deliveries_path, alert: t("communication_delivery_operations.invalid")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end

      def log_moderation_access!(record)
        RetentionHold.authorize!(Current.user)
        PlatformAdminAccessLog.record_access!(actor: Current.user, subject: record,
          reason: moderation_access_reason)
      rescue SecurityError
        raise Pundit::NotAuthorizedError
      end
  end
end

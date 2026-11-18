module Admin
  class CommunicationDeliveriesController < ApplicationController
    include ModerationAccess
    around_action :without_tenant
    rate_limit to: 12, within: 3.minutes, only: :reconcile,
      with: -> { redirect_to admin_communication_deliveries_path, alert: t("communication_delivery_operations.rate_limited") }

    def index
      authorize CommunicationDeliveryReconciliationEvent, :index?
      select_source
      deliveries = delivery_scope.order(:updated_at, :id)
      @pagy, @deliveries = pagy(:offset, moderation_access_reason ? deliveries : deliveries.none)
      if moderation_access_reason
        PlatformAdminAccessLog.record_accesses!(actor: Current.user, subjects: @deliveries,
          reason: moderation_access_reason)
      end
      response.headers["Cache-Control"] = "private, no-store"
    end

    def access
      authorize CommunicationDeliveryReconciliationEvent, :index?
      select_source
      redirect_to admin_communication_deliveries_path(family: @family),
        alert: (t("communication_delivery_operations.reason_required") unless grant_moderation_access)
    end

    def reconcile
      authorize CommunicationDeliveryReconciliationEvent, :create?
      raise Pundit::NotAuthorizedError unless moderation_access_reason
      select_source
      @delivery = delivery_scope.find(params[:id])

      options = { actor: Current.user, action: params[:action_kind], reason: params[:reason],
        access_reason: moderation_access_reason, non_delivery_confirmed: params[:non_delivery_confirmed] == "1" }
      if @source
        CommunicationDeliveryReconciliation.reconcile_notification(source: @source, record: @delivery,
          expected_attempt: params[:attempt], **options)
      else
        CommunicationDeliveryReconciliation.call(recipient: @delivery, expected_attempt: params[:attempt].to_s, **options)
      end
      redirect_to admin_communication_deliveries_path(family: @family), notice: t("communication_delivery_operations.reconciled")
    rescue CommunicationDeliveryReconciliation::InvalidAction, ActiveRecord::RecordInvalid
      redirect_to admin_communication_deliveries_path(family: @family), alert: t("communication_delivery_operations.invalid")
    end

    private
      def select_source
        @family = params[:family].presence
        return unless @family
        raise ActiveRecord::RecordNotFound unless NotificationEmailSource::FAMILIES.key?(@family)

        @source = NotificationEmailSource.new(@family)
      end

      def delivery_scope
        relation = @source ? @source.uncertain : CommunicationRecipient
        policy_scope(relation, policy_scope_class: CommunicationDeliveryReconciliationEventPolicy::RecipientScope)
      end

      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

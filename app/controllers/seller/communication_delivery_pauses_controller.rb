module Seller
  class CommunicationDeliveryPausesController < BaseController
    rate_limit to: 12, within: 3.minutes, only: :update,
      with: -> { redirect_to seller_communication_delivery_pauses_path, alert: t("communication_delivery_pauses.rate_limited") }

    def index
      authorize CommunicationDeliveryPause, :index?
      ActsAsTenant.with_tenant(Current.shop_access.shop) do
        @pagy, @pauses = pagy(:offset,
          policy_scope(CommunicationDeliveryPause).includes(:communication, :paused_by, :resumed_by)
            .order(paused_at: :desc, id: :desc))
        @counts = CommunicationRecipient.where(communication_id: @pauses.map(&:communication_id))
          .group(:communication_id, :status).count
      end
      response.headers["Cache-Control"] = "private, no-store"
    end

    def update
      pause = ActsAsTenant.with_tenant(Current.shop_access.shop) do
        policy_scope(CommunicationDeliveryPause).find(params[:id])
      end
      authorize pause
      CommunicationDeliveryControl.resume!(actor: Current.user, pause:)
      redirect_to seller_communication_delivery_pauses_path, notice: t("communication_delivery_pauses.resumed")
    rescue CommunicationDeliveryControl::InvalidAction, Pundit::NotAuthorizedError
      redirect_to seller_communication_delivery_pauses_path, alert: t("communication_delivery_pauses.unavailable")
    end
  end
end

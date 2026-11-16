module Seller
  class GroupRequestsController < ApplicationController
    around_action :with_shop

    def index
      @pagy, @requests = pagy(:offset,
        policy_scope(GroupRequest).where(status: "pending").order(:created_at, :id))
    end

    def accept
      @request = policy_scope(GroupRequest).find(params[:id])
      authorize @request, :decide?
      GroupWorkflow.decide_request!(
        actor: Current.user, request: @request, decision: "accepted",
        invitation_email: consent_params.fetch(:designated_email), consent_attributes: consent_params
      )
      redirect_to seller_group_requests_path, notice: t("groups.request_accepted")
    rescue GroupWorkflow::InvalidAction, ActiveRecord::RecordInvalid, KeyError
      redirect_to seller_group_requests_path, alert: t("groups.action_unavailable")
    end

    def refuse
      @request = policy_scope(GroupRequest).find(params[:id])
      authorize @request, :decide?
      GroupWorkflow.decide_request!(actor: Current.user, request: @request, decision: "refused",
        reason: params.require(:reason))
      redirect_to seller_group_requests_path, notice: t("groups.request_refused")
    rescue GroupWorkflow::InvalidAction, ActiveRecord::RecordInvalid, KeyError
      redirect_to seller_group_requests_path, alert: t("groups.action_unavailable")
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end

      def consent_params
        params.require(:consent).permit(:designated_email, :representative_name, :representative_role,
          :confirmation_channel, :confirmed_at)
      end
  end
end

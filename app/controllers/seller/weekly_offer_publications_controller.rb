module Seller
  class WeeklyOfferPublicationsController < ApplicationController
    around_action :with_shop

    def create
      @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:weekly_offer_id])
      authorize @offer, :publish?
      WeeklyOfferWorkflow.publish!(actor: Current.user, offer: @offer, token: params[:token])
      redirect_to seller_weekly_offer_path(@offer), notice: t("weekly_offers.published")
    rescue WeeklyOfferWorkflow::InvalidAction
      redirect_to seller_weekly_offer_path(@offer), alert: t("weekly_offers.preview_unavailable")
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end
  end
end

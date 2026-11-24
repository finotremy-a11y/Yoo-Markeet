module Seller
  class WeeklyOfferClosuresController < BaseController
    around_action :with_shop

    def create
      @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:weekly_offer_id])
      authorize @offer, :close?
      WeeklyOfferWorkflow.close!(actor: Current.user, offer: @offer)
      redirect_to seller_weekly_offer_path(@offer), notice: t("weekly_offers.closed")
    rescue WeeklyOfferWorkflow::InvalidAction
      redirect_to seller_weekly_offer_path(@offer), alert: t("weekly_offers.invalid")
    end

    private
      def with_shop(&block)
        @shop = Current.shop_access&.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end
  end
end

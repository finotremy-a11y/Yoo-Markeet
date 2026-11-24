module Seller
  class WeeklyOfferPreviewsController < BaseController
    around_action :with_shop

    def show
      response.headers["Cache-Control"] = "no-store"
      @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:weekly_offer_id])
      authorize @offer, :preview?
      preview = WeeklyOfferWorkflow.preview!(actor: Current.user, offer: @offer)
      @token, @snapshot = preview.values_at(:token, :snapshot)
      @products_pagy, @products = pagy(:offset, @snapshot.fetch("products"), page_key: "products_page")
      @groups_pagy, @groups = pagy(:offset, @snapshot.fetch("groups"), page_key: "groups_page")
    rescue WeeklyOfferWorkflow::InvalidAction
      redirect_to seller_weekly_offer_path(@offer), alert: t("weekly_offers.preview_unavailable")
    end

    private
      def with_shop(&block)
        @shop = Current.shop_access&.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end
  end
end

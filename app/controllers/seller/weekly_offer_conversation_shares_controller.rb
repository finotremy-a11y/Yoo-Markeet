module Seller
  class WeeklyOfferConversationSharesController < ApplicationController
    around_action :with_shop

    def new
      load_offer
      authorize @offer
      load_groups
    end

    def preview
      load_offer
      authorize @offer
      result = WeeklyOfferConversationShare.preview!(actor: Current.user, offer: @offer,
        group_ids: group_ids)
      @token, @groups = result.values_at(:token, :groups)
      response.headers["Cache-Control"] = "no-store"
      render :preview
    rescue WeeklyOfferConversationShare::InvalidAction, Pundit::NotAuthorizedError
      load_groups if @offer
      flash.now[:alert] = t("communications.weekly_offer_share_unavailable")
      render :new, status: :unprocessable_entity
    end

    def confirm
      load_offer
      authorize @offer
      WeeklyOfferConversationShare.share!(actor: Current.user, offer: @offer, token: params[:token])
      redirect_to seller_weekly_offer_path(@offer), notice: t("communications.weekly_offer_shared")
    rescue WeeklyOfferConversationShare::InvalidAction, Pundit::NotAuthorizedError
      redirect_to new_seller_weekly_offer_conversation_share_path(@offer),
        alert: t("communications.weekly_offer_share_stale")
    end

    private
      def load_offer
        @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:weekly_offer_id])
      end

      def load_groups
        @groups = ActsAsTenant.with_tenant(@shop) do
          Group.where(id: @offer.weekly_offer_targets.select(:group_id), status: "active")
            .order(:name, :id).to_a
        end
      end

      def group_ids
        values = params.dig(:weekly_offer_share, :group_ids)
        values.is_a?(Array) ? values.reject(&:blank?) : []
      end

      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end
  end
end

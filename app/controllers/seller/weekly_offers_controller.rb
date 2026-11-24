module Seller
  class WeeklyOffersController < BaseController
    around_action :with_shop

    def index
      authorize WeeklyOffer.new(shop: @shop), :seller_show?
      @pagy, @offers = pagy(:offset, policy_scope(WeeklyOffer).where(shop_id: @shop.id).order(created_at: :desc, id: :desc))
    end

    def show
      @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:id])
      authorize @offer, :seller_show?
      if @offer.draft?
        @items_pagy, items = pagy(:offset, @offer.weekly_offer_items.includes(:product).order(:id), page_key: "items_page")
        @targets_pagy, targets = pagy(:offset, @offer.weekly_offer_targets.includes(:group).order(:id), page_key: "targets_page")
        @items = items.map { |item| { "name" => item.product.name } }
        @targets = targets.map { |target| { "name" => target.group.name } }
      else
        snapshot = @offer.weekly_offer_events.find_by!(action: "published").event_data
        @items_pagy, @items = pagy(:offset, snapshot.fetch("products"), page_key: "items_page")
        @targets_pagy, @targets = pagy(:offset, snapshot.fetch("groups"), page_key: "targets_page")
      end
      @events_pagy, @events = pagy(:offset, @offer.weekly_offer_events.order(occurred_at: :desc, id: :desc), page_key: "events_page")
    end

    def new
      @offer = WeeklyOffer.new(shop: @shop)
      authorize @offer
      load_choices
    end

    def create
      authorize WeeklyOffer.new(shop: @shop), :create?
      @offer = WeeklyOfferWorkflow.prepare!(actor: Current.user, shop: @shop, attributes: offer_params,
        product_ids: ids(:product_ids), group_ids: ids(:group_ids))
      redirect_to seller_weekly_offer_path(@offer), notice: t("weekly_offers.saved")
    rescue WeeklyOfferWorkflow::InvalidAction, ActiveRecord::RecordInvalid
      @offer ||= WeeklyOffer.new(offer_params.merge(shop: @shop))
      load_choices
      flash.now[:alert] = t("weekly_offers.invalid")
      render :new, status: :unprocessable_entity
    end

    def edit
      @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:id])
      authorize @offer
      load_choices
    end

    def update
      @offer = policy_scope(WeeklyOffer).where(shop_id: @shop.id).find(params[:id])
      authorize @offer
      WeeklyOfferWorkflow.prepare!(actor: Current.user, shop: @shop, offer: @offer,
        expected_revision: params[:revision], attributes: offer_params,
        product_ids: ids(:product_ids), group_ids: ids(:group_ids))
      redirect_to seller_weekly_offer_path(@offer), notice: t("weekly_offers.saved")
    rescue WeeklyOfferWorkflow::InvalidAction, ActiveRecord::RecordInvalid
      load_choices
      flash.now[:alert] = t("weekly_offers.invalid")
      render :edit, status: :unprocessable_entity
    end

    private
      def with_shop(&block)
        @shop = Current.shop_access&.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end

      def offer_params
        values = params.require(:weekly_offer).permit(:title, :body, :week_starts_on, :orders_close_at).to_h
        values["orders_close_at"] = begin
          FulfillmentLocalTime.parse(values["orders_close_at"])
        rescue ArgumentError
          nil
        end
        values
      end

      def ids(name)
        value = params.dig(:weekly_offer, name)
        (value.is_a?(Array) ? value : value.to_s.split(/[\s,;]+/)).reject(&:blank?).map(&:to_s)
      end

      def load_choices
        @products_pagy, @products = pagy(:offset, Product.order(:name, :id), page_key: "products_page")
        @groups_pagy, @groups = pagy(:offset, Group.active_for_members.order(:name, :id), page_key: "groups_page")
        @product_ids = if params[:weekly_offer]
          ids(:product_ids)
        else
          @offer.persisted? ? @offer.weekly_offer_items.order(:product_id).pluck(:product_id).map(&:to_s) : []
        end
        @group_ids = if params[:weekly_offer]
          ids(:group_ids)
        else
          @offer.persisted? ? @offer.weekly_offer_targets.order(:group_id).pluck(:group_id).map(&:to_s) : []
        end
        @hidden_product_ids = @product_ids - @products.map { |product| product.id.to_s }
        @hidden_group_ids = @group_ids - @groups.map { |group| group.id.to_s }
      end
  end
end

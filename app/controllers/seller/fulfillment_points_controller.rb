module Seller
  class FulfillmentPointsController < ApplicationController
    around_action :with_shop
    around_action :with_fulfillment_time_zone

    def index
      @pagy, @points = pagy(:offset, policy_scope(FulfillmentPoint).order(:name, :id))
    end

    def new
      @point = FulfillmentPoint.new(shop: @shop)
      authorize @point
    end

    def create
      @point = FulfillmentPoint.new(point_params.merge(shop: @shop))
      authorize @point
      if @point.save
        redirect_to seller_fulfillment_point_path(@point), notice: t("fulfillment.saved")
      else
        render :new, status: :unprocessable_entity
      end
    end

    def show
      @point = policy_scope(FulfillmentPoint).find(params[:id])
      authorize @point
      @pagy, @slots = pagy(:offset, policy_scope(FulfillmentSlot).where(fulfillment_point: @point).order(:starts_at, :id))
      @slot = @point.fulfillment_slots.build(shop: @shop)
    end

    def edit
      @point = policy_scope(FulfillmentPoint).find(params[:id])
      authorize @point
    end

    def update
      @point = policy_scope(FulfillmentPoint).find(params[:id])
      authorize @point
      @point.lock!
      if @point.update(point_params)
        redirect_to seller_fulfillment_point_path(@point), notice: t("fulfillment.saved")
      else
        render :edit, status: :unprocessable_entity
      end
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        @shop.with_lock do
          authorize @shop, :update?
          ActsAsTenant.with_tenant(@shop, &block)
        end
      end

      def point_params
        params.require(:fulfillment_point).permit(:name, :mode, :location, :instructions, :active, :fee_cents)
      end

      def with_fulfillment_time_zone(&block)
        Time.use_zone("Paris", &block)
      end
  end
end

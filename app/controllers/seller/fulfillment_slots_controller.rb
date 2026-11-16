module Seller
  class FulfillmentSlotsController < ApplicationController
    around_action :with_shop
    around_action :with_fulfillment_time_zone

    def create
      @point = policy_scope(FulfillmentPoint).find(params[:fulfillment_point_id])
      @slot = @point.fulfillment_slots.build(slot_params.merge(shop: @shop))
      authorize @slot
      if valid_slot? && @slot.save
        redirect_to seller_fulfillment_point_path(@point), notice: t("fulfillment.saved")
      else
        @pagy, @slots = pagy(:offset, policy_scope(FulfillmentSlot).where(fulfillment_point: @point).order(:starts_at, :id))
        render "seller/fulfillment_points/show", status: :unprocessable_entity
      end
    end

    def edit
      @point = policy_scope(FulfillmentPoint).find(params[:fulfillment_point_id])
      @slot = policy_scope(FulfillmentSlot).where(fulfillment_point: @point).find(params[:id])
      authorize @slot
    end

    def update
      @point = policy_scope(FulfillmentPoint).find(params[:fulfillment_point_id])
      @slot = policy_scope(FulfillmentSlot).where(fulfillment_point: @point).find(params[:id])
      authorize @slot
      @slot.lock!
      @slot.assign_attributes(slot_params)
      if valid_slot? && @slot.save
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

      def slot_params
        params.require(:fulfillment_slot).permit(:starts_at, :ends_at, :closes_at, :capacity, :active)
      end

      def valid_slot?
        @slot.valid?
        %i[starts_at ends_at closes_at].each do |attribute|
          value = slot_params[attribute]
          next if value.nil?

          begin
            valid_format = value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2})?\z/)
            local = DateTime.iso8601(value) if valid_format
            periods = local && Time.find_zone!("Paris").tzinfo.periods_for_local(local)
            @slot.errors.add(attribute, t("fulfillment.invalid_local_time")) unless periods&.one?
          rescue Date::Error
            @slot.errors.add(attribute, t("fulfillment.invalid_local_time"))
          end
        end
        @slot.errors.empty?
      end

      def with_fulfillment_time_zone(&block)
        Time.use_zone("Paris", &block)
      end
  end
end

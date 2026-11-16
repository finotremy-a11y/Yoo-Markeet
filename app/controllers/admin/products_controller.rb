module Admin
  class ProductsController < ApplicationController
    include ModerationAccess
    around_action :without_tenant
    rate_limit to: 20, within: 1.hour, only: :moderate, with: -> { redirect_to admin_products_path, alert: t("flash.rate_limited") }

    def index
      authorize Product, :index?
      products = policy_scope(Product)
      return render :index unless moderation_access_reason

      @pagy, @products = pagy(:offset, products.includes(:shop).order(:name, :id))
      @products.each { |product| log_moderation_access!(product) }
    end

    def access_queue
      authorize Product, :index?
      redirect_to admin_products_path, alert: (t("flash.reviews.access_reason_required") unless grant_moderation_access)
    end

    def show
      @product = policy_scope(Product).includes(:shop, moderation_events: :actor).find(params[:id])
      authorize @product
      return redirect_to admin_products_path, alert: t("flash.reviews.access_reason_required") unless moderation_access_reason

      log_moderation_access!(@product)
      @pagy, @moderation_events = pagy(:offset, @product.moderation_events.order(id: :desc))
    end

    def moderate
      @product = policy_scope(Product).includes(:shop).find(params[:id])
      authorize @product
      log_moderation_access!(@product)
      event = @product.moderate!(actor: Current.user, **moderation_params.to_h.symbolize_keys)
      ModerationNotificationJob.perform_later("moderation", @product.shop_id, event.id)
      redirect_to admin_product_path(@product), notice: t("flash.product_moderation.recorded")
    rescue ActiveRecord::RecordInvalid
      redirect_to admin_product_path(@product), alert: t("flash.product_moderation.invalid")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end

      def moderation_params
        params.require(:moderation).permit(:measure, :category, :reason, :corrections)
      end
  end
end

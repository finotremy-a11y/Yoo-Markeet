module Seller
  class ShopMediaController < BaseController
    rate_limit to: 30, within: 1.hour, only: :create, with: -> { render json: { error: I18n.t("shop_media.errors.rate_limited") }, status: :too_many_requests }
    around_action :with_shop

    def create
      product = Product.find(params[:product_id]) if params[:product_id].present?
      candidate = ShopMedia.new(shop: @shop, product: product, kind: params[:kind])
      authorize candidate
      media = ShopMediaUpload.call(shop: @shop, product: product, kind: params[:kind], upload: params[:file], user: Current.user, alt_text: params[:alt_text])
      respond_to do |format|
        format.html { redirect_back fallback_location: shop_path, notice: t("shop_media.queued") }
        format.json { render json: { id: media.id, scan_status: media.scan_status }, status: :accepted }
      end
    rescue ShopMediaUpload::InvalidUpload
      upload_error("invalid_upload")
    rescue ShopMediaUpload::LimitReached
      upload_error("limit_reached")
    rescue ActiveRecord::RecordInvalid
      upload_error("invalid_upload")
    end

    def show
      media = policy_scope(ShopMedia).find(params[:id])
      @shop.with_lock do
        media.reload
        Current.user.reload
        authorize media
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        send_data media.blob.download, type: media.blob.content_type, disposition: "inline", filename: media.blob.filename.to_s
      end
    end

    def destroy
      media = policy_scope(ShopMedia).find(params[:id])
      User.transaction do
        ShopSelection.lock_current_context!(user: Current.user)
        @shop.lock!
        media.reload
        Current.user.reload
        authorize media
        blob = media.blob
        media.destroy!
        blob&.purge
      end
      respond_to do |format|
        format.html { redirect_back fallback_location: shop_path, notice: t("shop_media.removed") }
        format.json { head :no_content }
      end
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(@shop, &block)
      end

      def upload_error(error)
        respond_to do |format|
          format.html { redirect_back fallback_location: shop_path, alert: t("shop_media.errors.#{error}") }
          format.json { render json: { error: t("shop_media.errors.#{error}") }, status: :unprocessable_entity }
        end
      end
  end
end

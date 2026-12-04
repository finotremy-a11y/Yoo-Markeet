module Seller
  class ProductCodeCorrectionPreviewsController < BaseController
    include ProductCodeCorrectionHandling

    rate_limit to: 10, within: 10.minutes, only: :create, by: -> { Current.user.id },
      with: -> { render plain: t("product_code_correction.errors.rate_limited"), status: :too_many_requests }

    def create
      load_correction_product
      @preview = ProductCodeCorrectionWorkflow.preview!(product_id: @product.id, new_code: params[:new_code],
        reason: params[:reason], shop: @shop, actor: Current.user)
      render "seller/product_code_corrections/preview"
    end
  end
end

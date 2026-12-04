module Seller
  class ProductCodeCorrectionsController < BaseController
    include ProductCodeCorrectionHandling

    rate_limit to: 5, within: 10.minutes, only: :create, by: -> { Current.user.id },
      with: -> { render plain: t("product_code_correction.errors.rate_limited"), status: :too_many_requests }

    def new
      load_correction_product
    end

    def create
      load_correction_product
      ProductCodeCorrectionWorkflow.confirm!(product_id: @product.id, token: params[:token],
        password: params[:password], shop: @shop, actor: Current.user)

      redirect_to edit_seller_product_path(@product), notice: t("product_code_correction.completed"), status: :see_other
    end
  end
end

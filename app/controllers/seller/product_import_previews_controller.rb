module Seller
  class ProductImportPreviewsController < BaseController
    include ProductImportPreviewHandling
    rate_limit to: 5, within: 1.hour, only: :create,
      with: -> { redirect_to seller_products_path, alert: t("flash.products.import_rate_limited") }

    def create
      authorize_product_import
      @preview = ProductImportWorkflow.prepare!(file: params[:file], shop: @shop, actor: Current.user)
      render :show
    end
  end
end

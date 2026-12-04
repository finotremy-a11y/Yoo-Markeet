module Seller
  class ProductImportConfirmationsController < BaseController
    include ProductImportPreviewHandling

    def create
      authorize_product_import
      @created, @updated = ProductImportWorkflow.confirm!(token: params[:token], shop: @shop, actor: Current.user)
      render "seller/product_import_previews/receipt"
    end
  end
end

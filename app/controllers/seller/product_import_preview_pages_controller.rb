module Seller
  class ProductImportPreviewPagesController < BaseController
    include ProductImportPreviewHandling

    def create
      authorize_product_import
      @preview = ProductImportWorkflow.review!(token: params[:token], page: params[:page], shop: @shop, actor: Current.user)
      render "seller/product_import_previews/show"
    end
  end
end

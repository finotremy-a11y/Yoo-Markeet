module ProductImportPreviewHandling
  extend ActiveSupport::Concern

  included do
    before_action :require_product_import_preview
    around_action :with_locked_seller_shop
    rescue_from ProductImportWorkflow::Invalid, with: :render_invalid_import
    rescue_from ProductImportWorkflow::Changed, with: :render_changed_import
    rescue_from ProductImportWorkflow::Unavailable, with: :render_unavailable_import
  end

  private
    def require_product_import_preview
      response.headers["Cache-Control"] = "private, no-store"
      head :not_found unless Rails.configuration.x.product_import_preview_enabled
    end

    def authorize_product_import
      authorize Product.new(shop: @shop), :create?
    end

    def render_invalid_import(error)
      @errors = error.errors
      render "seller/product_import_previews/invalid", status: :unprocessable_entity
    end

    def render_changed_import
      render plain: t("product_import_preview.changed"), status: :conflict
    end

    def render_unavailable_import
      render plain: t("product_import_preview.unavailable"), status: :unprocessable_entity
    end
end

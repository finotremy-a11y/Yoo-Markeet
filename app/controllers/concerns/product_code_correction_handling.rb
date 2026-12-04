module ProductCodeCorrectionHandling
  extend ActiveSupport::Concern

  included do
    before_action :require_product_code_correction
    around_action :with_locked_seller_shop
    rescue_from ProductCodeCorrectionWorkflow::Invalid, with: :render_correction_error
  end

  private
    def require_product_code_correction
      response.headers["Cache-Control"] = "private, no-store"
      head :not_found unless Rails.configuration.x.product_code_correction_enabled
    end

    def load_correction_product
      @product = policy_scope(Product).find(params[:product_id])
      authorize @product, :create?, policy_class: ProductCodeCorrectionPolicy
    end

    def render_correction_error(error)
      render plain: t("product_code_correction.errors.#{error.code}"), status: :unprocessable_entity
    end
end

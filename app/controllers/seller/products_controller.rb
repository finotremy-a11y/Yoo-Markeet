module Seller
  class ProductsController < BaseController
    include SellerStockScreen

    around_action :with_locked_seller_shop

    def index
      @pagy, @products = pagy(:offset, policy_scope(Product).includes(:product_category, :price_rules).order(:name, :id))
    end

    def new
      @product = Product.new
      load_pricing_values
      authorize @product
      load_product_categories
    end

    def create
      @product = Product.new(product_params)
      authorize @product
      if save_product
        redirect_to seller_products_path, notice: t("flash.products.created")
      else
        load_product_categories
        load_pricing_values
        @pricing_values.merge!(pricing_params.to_h)
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      @product = policy_scope(Product).find(params[:id])
      authorize @product
      load_product_categories
      load_moderation_events
      load_media
      load_pricing_values
      load_inventory
    end

    def update
      @product = policy_scope(Product).find(params[:id])
      authorize @product
      @product.assign_attributes(product_params)
      if save_product
        redirect_to seller_products_path, notice: t("flash.products.updated")
      else
        load_product_categories
        load_moderation_events
        load_media
        load_pricing_values
        @pricing_values.merge!(pricing_params.to_h)
        load_inventory
        render :edit, status: :unprocessable_entity
      end
    end

    def publish
      @product = policy_scope(Product).find(params[:id])
      authorize @product
      @product.with_lock do
        if @product.moderation_status == "suspended"
          redirect_to seller_products_path, alert: t("flash.products.suspended")
        else
          @product.update!(published: true)
          redirect_to seller_products_path, notice: t("flash.products.published")
        end
      end
    end

    def unpublish
      @product = policy_scope(Product).find(params[:id])
      authorize @product
      @product.with_lock { @product.update!(published: false) }
      redirect_to seller_products_path, notice: t("flash.products.unpublished")
    end

    private
      def load_product_categories
        @product_categories = policy_scope(ProductCategory).order(:name, :id).to_a
        if @product.product_category&.archived_at?
          @product_categories << @product.product_category
        end
      end

      # Media stay reserved to the owner until their permission is decided (bloc 13).
      def load_media
        @shop_media = Current.shop_access.owner? ? policy_scope(ShopMedia).where(product_id: @product.id).order(:id).to_a : []
      end

      def load_moderation_events
        @events_pagy, @moderation_events = pagy(:offset, @product.moderation_events.order(created_at: :desc, id: :desc))
      end

      def load_pricing_values
        @pricing_values = {}
        ProductPricing::PRICE_SCOPES.each do |key, scope|
          customer_type, threshold = scope
          rule = if threshold == :quantity
            @product.price_rules.active.where(customer_type: customer_type).where.not(minimum_quantity: nil).order(minimum_quantity: :desc).first
          else
            @product.price_rules.active.find_by(customer_type: customer_type, minimum_quantity: threshold)
          end
          @pricing_values[key] = rule&.price_cents && format("%d.%02d", rule.price_cents / 100, rule.price_cents % 100)
          @pricing_values["#{key}_basis"] = rule&.price_basis
          @pricing_values["#{key}_gross_ht"] = format_cents(rule&.gross_unit_ht_cents)
          @pricing_values["#{key}_discount_ht"] = format_cents(rule&.discount_unit_ht_cents)
          @pricing_values["#{key}_discount_percent"] = rule&.discount_percent&.to_s("F")
        end
        %w[quantity individual_quantity professional_quantity group_quantity].each do |key|
          customer_type, = ProductPricing::PRICE_SCOPES.fetch(key)
          rule = @product.price_rules.active.where(customer_type: customer_type).where.not(minimum_quantity: nil).order(minimum_quantity: :desc).first
          @pricing_values["#{key}_minimum_quantity"] = rule&.minimum_quantity&.to_s("F")
        end
      end

      def format_cents(cents)
        cents && format("%d.%02d", cents / 100, cents % 100)
      end

      def load_inventory
        load_stock_screen if Current.shop_access.allows?(:stock)
      end

      def save_product
        pricing_submitted = params[:pricing].present?
        Product.transaction(requires_new: true) do
          @product.unit = UnitOfMeasure.label(@product.unit_code) if @product.new_record? && @product.unit_code.present?
          category_id = params[:product].fetch(:product_category_id, @product.product_category_id)
          save = lambda do
            ProductCategorySelection.save!(product: @product, actor: Current.user, category_id:)
            ProductPricing.replace_rules!(product: @product, values: pricing_params.to_h, actor: Current.user) if pricing_submitted
          end
          pricing_submitted ? @product.with_explicit_price_rule_replacement(&save) : save.call
        end
        true
      rescue ActiveRecord::RecordInvalid => error
        @product.errors.add(:base, :invalid) unless error.record == @product
        false
      rescue ActiveRecord::RecordNotUnique => error
        cause = error.cause
        raise unless cause.is_a?(PG::UniqueViolation) &&
          [ Product::CODE_UNIQUE_INDEX, ProductCodeReservation::UNIQUE_INDEX ].include?(
            cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME))

        @product.errors.add(:code, :taken)
        false
      rescue ArgumentError => error
        Rails.logger.info("Rejected product pricing configuration for product #{@product.id || 'new'}: #{error.class}")
        @product.errors.add(:base, t("products.errors.invalid"))
        false
      end

      def product_params
        params.require(:product).permit(:name, :description, :origin, :code, :unit_code, :minimum_quantity,
          :quantity_step, :available, :tax_rate_percent, :tax_treatment, :tax_legal_reference).tap do |attributes|
          %i[tax_rate_percent tax_treatment].each do |field|
            attributes[field] = nil if attributes[field] == ""
          end
        end
      end

      def pricing_params
        fields = ProductPricing::PRICE_SCOPES.keys.flat_map do |key|
          [ key, "#{key}_basis", "#{key}_gross_ht", "#{key}_discount_ht", "#{key}_discount_percent" ]
        end
        thresholds = %w[quantity_minimum_quantity individual_quantity_minimum_quantity professional_quantity_minimum_quantity group_quantity_minimum_quantity]
        params.fetch(:pricing, {}).permit(*fields, *thresholds)
      end
  end
end

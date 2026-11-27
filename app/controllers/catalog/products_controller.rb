module Catalog
  class ProductsController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant

    def index
      @query = params[:q]
      @category = params[:category]
      @category_id = params[:category_id]
      if invalid_filters?
        Rails.logger.info("Rejected invalid public catalog filters")
        skip_policy_scope
        return head :bad_request
      end

      products = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope)
      @product_categories = ProductCategory.where(id: products.select(:product_category_id)).order(:name, :id)
      products = products.includes(:shop).preload(:product_category)
      if @query.present?
        term = "%#{ActiveRecord::Base.sanitize_sql_like(@query.strip)}%"
        products = products.where("products.name ILIKE :term OR products.description ILIKE :term OR shops.name ILIKE :term", term: term)
      end
      products = products.where(product_category_id: @category_id) if @category_id.present?
      products = products.where(product_category_id: nil, category: @category) if @category.present?
      @pagy, @products = pagy(:offset, products.order("products.name", "products.id"))
    end

    def show
      @product = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope).includes(:shop, :product_category).find(params[:id])
      authorize @product, policy_class: PublicProductPolicy
      @favorited = policy_scope(ProductFavorite).exists?(product_id: @product.id) if resume_session
      @media = policy_scope(ShopMedia, policy_scope_class: PublicShopMediaPolicy::Scope).where(product_id: @product.id).order(:id).to_a
      @orderable_configuration, @price, @inventory = ActsAsTenant.with_tenant(@product.shop) do
        configured = @product.orderable_configuration?
        price = @product.price_for(customer_type: "individual", quantity: @product.minimum_quantity) if configured
        [ configured, price, @product.inventory ]
      end
    end

    private
      def invalid_filters?
        return true if [ @query, @category ].any? { |value| !value.nil? && (!value.is_a?(String) || value.length > 200) }
        return true if !@category_id.nil? && !@category_id.is_a?(String)
        return true if @category_id.present? &&
          (!@category_id.match?(/\A[1-9]\d{0,18}\z/) || @category_id.to_i > 9_223_372_036_854_775_807)

        @category_id.present? && @category.present?
      end

      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

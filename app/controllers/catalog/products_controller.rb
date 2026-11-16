module Catalog
  class ProductsController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant

    def index
      @query = params[:q]
      @category = params[:category]
      if [ @query, @category ].any? { |value| value.present? && (!value.is_a?(String) || value.length > 200) }
        skip_policy_scope
        return head :bad_request
      end

      products = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope).includes(:shop)
      if @query.present?
        term = "%#{ActiveRecord::Base.sanitize_sql_like(@query.strip)}%"
        products = products.where("products.name ILIKE :term OR products.description ILIKE :term OR shops.name ILIKE :term", term: term)
      end
      products = products.where(category: @category) if @category.present?
      @pagy, @products = pagy(:offset, products.order("products.name", "products.id"))
    end

    def show
      @product = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope).includes(:shop).find(params[:id])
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
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

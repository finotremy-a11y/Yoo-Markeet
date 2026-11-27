module Catalog
  class ShopsController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant

    def index
      @query = params[:q]
      if @query.present? && (!@query.is_a?(String) || @query.length > 200)
        skip_policy_scope
        return head :bad_request
      end

      shops = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope)
      if @query.present?
        term = "%#{ActiveRecord::Base.sanitize_sql_like(@query.strip)}%"
        shops = shops.where("shops.name ILIKE :term OR shops.city ILIKE :term", term: term)
      end
      @pagy, @shops = pagy(:offset, shops.order(:name, :id))
    end

    def show
      @shop = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope).find(params[:id])
      authorize @shop, policy_class: PublicShopPolicy
      @pagy, @products = pagy(:offset, Product.visible_in_catalog.where(shop_id: @shop.id).includes(:product_category).order(:name, :id))
      @following = policy_scope(ShopFollow).exists?(shop_id: @shop.id) if resume_session
      @media = policy_scope(ShopMedia, policy_scope_class: PublicShopMediaPolicy::Scope).where(shop_id: @shop.id, product_id: nil).order(:id).to_a
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

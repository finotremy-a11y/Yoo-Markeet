module Catalog
  class FavoritesController < ApplicationController
    around_action :without_tenant

    def index
      favorites = policy_scope(ProductFavorite).where(product_id: Product.visible_in_catalog.select(:id))
        .includes(product: :shop).order(created_at: :desc, id: :desc)
      @pagy, @favorites = pagy(:offset, favorites)
    end

    def create
      product = policy_scope(Product, policy_scope_class: PublicProductPolicy::Scope).includes(:shop).find(params[:product_id])
      Current.user.with_lock do
        favorite = ProductFavorite.new(user: Current.user, product: product, shop: product.shop)
        authorize favorite
        ProductFavorite.create_or_find_by!(user: Current.user, product: product, shop: product.shop)
      end
      redirect_to catalog_product_path(product), notice: t("flash.discovery.favorited")
    end

    def destroy
      favorite = policy_scope(ProductFavorite).find_by!(product_id: params[:product_id])
      authorize favorite
      favorite.destroy!
      redirect_to catalog_favorites_path, notice: t("flash.discovery.unfavorited")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

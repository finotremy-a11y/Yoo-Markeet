module Catalog
  class PostsController < ApplicationController
    allow_unauthenticated_access
    around_action :without_tenant

    def index
      @shop = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope).find(params[:shop_id])
      posts = policy_scope(ShopPost, policy_scope_class: PublicShopPostPolicy::Scope).where(shop_id: @shop.id).order(created_at: :desc, id: :desc)
      @pagy, @posts = pagy(:offset, posts)
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

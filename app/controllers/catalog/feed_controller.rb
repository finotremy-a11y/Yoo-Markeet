module Catalog
  class FeedController < ApplicationController
    around_action :without_tenant

    def index
      followed = policy_scope(ShopFollow).select(:shop_id)
      posts = policy_scope(ShopPost, policy_scope_class: PublicShopPostPolicy::Scope)
        .where(shop_id: followed).includes(:shop).order(created_at: :desc, id: :desc)
      @pagy, @posts = pagy(:offset, posts)
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

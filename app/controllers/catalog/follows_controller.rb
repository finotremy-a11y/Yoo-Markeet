module Catalog
  class FollowsController < ApplicationController
    around_action :without_tenant

    def create
      shop = policy_scope(Shop, policy_scope_class: PublicShopPolicy::Scope).find(params[:shop_id])
      Current.user.with_lock do
        follow = ShopFollow.new(user: Current.user, shop: shop)
        authorize follow
        ShopFollow.create_or_find_by!(user: Current.user, shop: shop)
      end
      redirect_to catalog_shop_path(shop), notice: t("flash.discovery.followed")
    end

    def destroy
      follow = policy_scope(ShopFollow).find_by!(shop_id: params[:shop_id])
      authorize follow
      follow.destroy!
      redirect_to catalog_feed_index_path, notice: t("flash.discovery.unfollowed")
    end

    private
      def without_tenant(&block)
        ActsAsTenant.without_tenant(&block)
      end
  end
end

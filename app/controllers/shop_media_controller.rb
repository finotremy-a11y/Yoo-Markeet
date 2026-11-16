class ShopMediaController < ApplicationController
  allow_unauthenticated_access
  around_action :without_tenant

  def show
    media = policy_scope(ShopMedia, policy_scope_class: PublicShopMediaPolicy::Scope).find(params[:id])
    media.shop.with_lock("FOR NO KEY UPDATE") do
      media.reload
      if media.product_id
        media.product.with_lock do
          authorize media, policy_class: PublicShopMediaPolicy
          send_image(media)
        end
      else
        authorize media, policy_class: PublicShopMediaPolicy
        send_image(media)
      end
    end
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end

    def send_image(media)
      response.headers["Cache-Control"] = "private, no-store"
      response.headers["X-Content-Type-Options"] = "nosniff"
      send_data media.blob.download, type: media.blob.content_type, disposition: "inline", filename: media.blob.filename.to_s
    end
end

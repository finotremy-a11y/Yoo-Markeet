module Seller
  class PostsController < BaseController
    around_action :with_shop
    rate_limit to: 20, within: 1.hour, only: :create, with: -> { redirect_to seller_posts_path, alert: t("flash.rate_limited") }

    def index
      @post = ShopPost.new
      @pagy, @posts = pagy(:offset, policy_scope(ShopPost).order(created_at: :desc, id: :desc))
    end

    def create
      @post = ShopPost.new(post_params)
      authorize @post
      if @post.save
        redirect_to seller_posts_path, notice: t("flash.discovery.posted")
      else
        @pagy, @posts = pagy(:offset, policy_scope(ShopPost).order(created_at: :desc, id: :desc))
        render :index, status: :unprocessable_entity
      end
    end

    private
      def with_shop(&block)
        ShopPost.transaction do
          ConversationWorkflow.lock_actor!(Current.user)
          with_locked_seller_shop(&block)
        end
      end

      def post_params
        params.require(:shop_post).permit(:body)
      end
  end
end

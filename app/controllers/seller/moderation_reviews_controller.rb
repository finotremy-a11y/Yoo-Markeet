module Seller
  class ModerationReviewsController < ApplicationController
    around_action :with_shop
    rate_limit to: 10, within: 1.hour, only: %i[create provide_information], with: -> { redirect_to seller_moderation_reviews_path, alert: t("flash.rate_limited") }

    def index
      @pagy, @reviews = pagy(:offset, policy_scope(ProductModerationReview).includes(:product).order(created_at: :desc, id: :desc))
    end

    def show
      @review = policy_scope(ProductModerationReview).includes(:product).find(params[:id])
      authorize @review
      visible_events = @review.events.where(event_type: %w[submitted acknowledged information_requested information_provided deadline_extended deadline_notification_delivered decided decision_corrections])
      @pagy, @events = pagy(:offset, visible_events.order(id: :desc))
      @attachments = policy_scope(ProductReviewAttachment).where(product_moderation_review: @review).includes(:blob).order(:id).to_a
    end

    def create
      product = policy_scope(Product).find(params[:product_id])
      authorize ProductModerationReview.new(shop: @shop, product: product, seller: Current.user), :create?
      review = ProductModerationReviewWorkflow.submit!(product: product, actor: Current.user, statement: params[:statement])
      ModerationNotificationJob.perform_later("receipt", @shop.id, review.id)
      redirect_to seller_moderation_review_path(review), notice: t("flash.reviews.submitted")
    rescue ArgumentError, ActiveRecord::RecordInvalid
      redirect_to edit_seller_product_path(product), alert: t("flash.reviews.invalid")
    end

    def provide_information
      review = policy_scope(ProductModerationReview).find(params[:id])
      authorize review
      ProductModerationReviewWorkflow.provide_information!(review: review, actor: Current.user, message: params[:message])
      redirect_to seller_moderation_review_path(review), notice: t("flash.reviews.provided")
    rescue ArgumentError, AASM::InvalidTransition, ActiveRecord::RecordInvalid
      redirect_to seller_moderation_review_path(review), alert: t("flash.reviews.invalid")
    end

    private
      def with_shop(&block)
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        @shop.with_lock do
          authorize @shop, :update?
          ActsAsTenant.with_tenant(@shop, &block)
        end
      end
  end
end

module Seller
  class ReviewAttachmentsController < ApplicationController
    around_action :with_shop
    rate_limit to: 10, within: 1.hour, only: :create, with: -> { redirect_to seller_moderation_reviews_path, alert: t("flash.rate_limited") }

    def create
      review = policy_scope(ProductModerationReview).find(params[:moderation_review_id])
      review.product.with_lock do
        review.reload
        attachment = ProductReviewAttachment.new(product_moderation_review: review)
        authorize attachment
        if review.attachments.where.not(scan_status: "rejected").count >= 8
          return redirect_to seller_moderation_review_path(review), alert: t("reviews.attachment_limit")
        end
        ProductReviewAttachmentUpload.call(review: review, upload: params[:file])
        redirect_to seller_moderation_review_path(review), notice: t("reviews.attachment_queued")
      end
    rescue ProductReviewAttachmentUpload::InvalidUpload
      redirect_to seller_moderation_review_path(review), alert: t("reviews.invalid_attachment")
    end

    private
      def with_shop(&block)
        shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(shop) do
          shop.with_lock do
            authorize shop, :update?
            block.call
          end
        end
      end
  end
end

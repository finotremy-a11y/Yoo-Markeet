class ProductModerationReviewMailer < ApplicationMailer
  after_deliver :record_receipt, if: -> { action_name == "receipt" }

  def receipt(review_id)
    ActsAsTenant.without_tenant do
      @review = ProductModerationReview.includes(:seller, :product, :shop).find(review_id)
      required_mail to: @review.seller.email_address, subject: I18n.t("mailers.product_review.receipt_subject", reference: @review.reference)
    end
  end

  def manual_receipt(review_id)
    ActsAsTenant.without_tenant do
      @review = ProductModerationReview.includes(:seller, :product, :shop).find(review_id)
      required_mail to: @review.seller.email_address, subject: I18n.t("mailers.product_review.receipt_subject", reference: @review.reference),
        template_name: "receipt"
    end
  end

  def update(review_id, event_id)
    ActsAsTenant.without_tenant do
      @review = ProductModerationReview.includes(:seller, :product).find(review_id)
      @event = @review.events.find(event_id)
      @corrections = @review.events.where(event_type: "decision_corrections").order(id: :desc).first if @event.event_type == "decided"
      required_mail to: @review.seller.email_address, subject: I18n.t("mailers.product_review.subject", reference: @review.reference)
    end
  end

  private
    def record_receipt
      ActsAsTenant.with_tenant(@review.shop) { ProductModerationReviewWorkflow.acknowledge_delivery!(review: @review) }
    end
end

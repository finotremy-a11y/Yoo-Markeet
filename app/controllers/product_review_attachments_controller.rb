class ProductReviewAttachmentsController < ApplicationController
  include ModerationAccess
  around_action :without_tenant

  def show
    attachment = policy_scope(ProductReviewAttachment).includes(:blob, product_moderation_review: :shop).find(params[:id])
    authorize attachment
    if Current.user.platform_admin?
      log_moderation_access!(attachment)
    end
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data attachment.blob.download, filename: attachment.blob.filename.sanitized,
      type: attachment.blob.content_type, disposition: "attachment"
  end

  private
    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

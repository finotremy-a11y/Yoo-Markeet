class ProductReviewAttachmentPolicy < ApplicationPolicy
  def show?
    record.clean? && ProductModerationReviewPolicy.new(user, record.product_moderation_review).show?
  end

  def create?
    review = record.product_moderation_review
    seller = user&.active? && user.seller? && review.seller_id == user.id && review.shop.closed_at.nil?
    (seller || staff_permission?(review.shop, :catalog)) && !review.decided? && !review.superseded?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      if user&.platform_admin? && Current.session&.user_id == user.id && Current.session.mfa_verified_at.present?
        scope.all
      elsif (shop_id = staff_shop_id(:catalog))
        scope.joins(:product_moderation_review).where(product_moderation_reviews: { shop_id: })
      else
        scope.joins(:product_moderation_review).where(product_moderation_reviews: { seller_id: user&.id })
      end
    end
  end
end

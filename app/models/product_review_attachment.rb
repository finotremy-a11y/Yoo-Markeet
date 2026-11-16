# == Schema Information
#
# Table name: product_review_attachments
#
#  id                           :bigint           not null, primary key
#  scan_result                  :string
#  scan_status                  :string           default("pending"), not null
#  scanned_at                   :datetime
#  created_at                   :datetime         not null
#  updated_at                   :datetime         not null
#  blob_id                      :bigint
#  product_moderation_review_id :bigint           not null
#  shop_id                      :bigint           not null
#
# Indexes
#
#  index_product_review_attachments_on_blob_id  (blob_id) UNIQUE
#  index_product_review_attachments_on_shop_id  (shop_id)
#  index_review_attachments_on_review           (product_moderation_review_id)
#
# Foreign Keys
#
#  fk_rails_...  (blob_id => active_storage_blobs.id)
#  fk_rails_...  (product_moderation_review_id => product_moderation_reviews.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductReviewAttachment < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product_moderation_review
  belongs_to :blob, class_name: "ActiveStorage::Blob", optional: true

  validates :scan_status, inclusion: { in: %w[pending clean rejected] }
  validate :review_belongs_to_shop
  after_create_commit :enqueue_scan

  def clean?
    scan_status == "clean" && blob_id.present?
  end

  private
    def review_belongs_to_shop
      errors.add(:product_moderation_review, :invalid) unless product_moderation_review&.shop_id == shop_id
    end

    def enqueue_scan
      ScanProductReviewAttachmentJob.perform_later(shop_id, id)
    end
end

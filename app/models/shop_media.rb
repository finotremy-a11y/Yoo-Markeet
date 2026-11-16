# == Schema Information
#
# Table name: shop_media
#
#  id          :bigint           not null, primary key
#  alt_text    :string(200)      not null
#  kind        :string           not null
#  scan_result :string
#  scan_status :string           default("pending"), not null
#  scanned_at  :datetime
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  blob_id     :bigint
#  product_id  :bigint
#  shop_id     :bigint           not null
#
# Indexes
#
#  index_shop_media_on_active_logo  (shop_id) UNIQUE WHERE (((kind)::text = 'logo'::text) AND ((scan_status)::text <> 'rejected'::text))
#  index_shop_media_on_blob_id      (blob_id) UNIQUE
#  index_shop_media_on_limits       (shop_id,kind,product_id,scan_status)
#  index_shop_media_on_product_id   (product_id)
#  index_shop_media_on_shop_id      (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  (blob_id => active_storage_blobs.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ShopMedia < ApplicationRecord
  acts_as_tenant :shop

  KINDS = %w[logo shop_photo product_image].freeze
  LIMITS = { "logo" => 1, "shop_photo" => 8, "product_image" => 8 }.freeze
  MAX_FILE_SIZE = 5.megabytes
  ALLOWED_CONTENT_TYPES = %w[image/jpeg image/png].freeze

  belongs_to :product, optional: true
  belongs_to :blob, class_name: "ActiveStorage::Blob", optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :alt_text, presence: true, length: { maximum: 200 }
  validates :scan_status, inclusion: { in: %w[pending clean rejected] }
  validate :product_matches_shop

  scope :clean, -> { where(scan_status: "clean").where.not(blob_id: nil) }

  after_create_commit :enqueue_scan

  def clean?
    scan_status == "clean" && blob_id.present?
  end

  private
    def product_matches_shop
      errors.add(:product, :invalid) if (kind == "product_image") != product.present? || (product && product.shop_id != shop_id)
    end

    def enqueue_scan
      ScanShopMediaJob.perform_later(shop_id, id)
    end
end

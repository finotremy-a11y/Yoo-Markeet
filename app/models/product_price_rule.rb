# == Schema Information
#
# Table name: product_price_rules
#
#  id               :bigint           not null, primary key
#  customer_type    :string
#  minimum_quantity :decimal(12, 3)
#  price_cents      :integer          not null
#  superseded_at    :datetime
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  created_by_id    :bigint           not null
#  product_id       :bigint           not null
#  shop_id          :bigint           not null
#
# Indexes
#
#  index_active_base_price_rule                (product_id) UNIQUE WHERE ((customer_type IS NULL) AND (minimum_quantity IS NULL) AND (superseded_at IS NULL))
#  index_active_combined_price_rule            (product_id,customer_type,minimum_quantity) UNIQUE WHERE ((customer_type IS NOT NULL) AND (minimum_quantity IS NOT NULL) AND (superseded_at IS NULL))
#  index_active_customer_price_rule            (product_id,customer_type) UNIQUE WHERE ((customer_type IS NOT NULL) AND (minimum_quantity IS NULL) AND (superseded_at IS NULL))
#  index_active_quantity_price_rule            (product_id,minimum_quantity) UNIQUE WHERE ((customer_type IS NULL) AND (minimum_quantity IS NOT NULL) AND (superseded_at IS NULL))
#  index_product_price_rules_on_created_by_id  (created_by_id)
#  index_product_price_rules_on_product_id     (product_id)
#  index_product_price_rules_on_shop_id        (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([product_id, shop_id] => products[id, shop_id])
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ProductPriceRule < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :product
  belongs_to :created_by, class_name: "User"

  CUSTOMER_TYPES = %w[individual professional group].freeze

  scope :active, -> { where(superseded_at: nil) }

  validates :price_cents, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :customer_type, inclusion: { in: CUSTOMER_TYPES }, allow_nil: true
  validates :minimum_quantity, numericality: { greater_than: 0 }, allow_nil: true
  validate :product_matches_shop
  before_update :only_allow_superseding
  before_destroy :prevent_changes

  private
    def only_allow_superseding
      return if will_save_change_to_superseded_at? && superseded_at_in_database.nil? &&
        (changes_to_save.keys - %w[superseded_at updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end

    def product_matches_shop
      errors.add(:product, :invalid) unless product && product.shop_id == shop_id
    end
end

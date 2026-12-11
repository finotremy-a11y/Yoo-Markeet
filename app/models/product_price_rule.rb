# == Schema Information
#
# Table name: product_price_rules
#
#  id               :bigint           not null, primary key
#  customer_type    :string
#  discount_percent :decimal(7, 4)
#  discount_unit_ht_cents :bigint
#  gross_unit_ht_cents :bigint
#  minimum_quantity :decimal(12, 3)
#  price_basis      :string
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
  validates :price_basis, inclusion: { in: %w[ht ttc] }, allow_nil: true
  validates :customer_type, inclusion: { in: CUSTOMER_TYPES }, allow_nil: true
  validates :minimum_quantity, numericality: { greater_than: 0 }, allow_nil: true
  validate :product_matches_shop
  validate :fiscal_price_is_consistent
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

    def fiscal_price_is_consistent
      metadata = [ price_basis, gross_unit_ht_cents, discount_unit_ht_cents, discount_percent ]
      return if metadata.all?(&:nil?)

      unless price_basis.in?(%w[ht ttc]) && gross_unit_ht_cents.is_a?(Integer) &&
          gross_unit_ht_cents.between?(0, ProductPricing::MAX_PRICE_CENTS)
        errors.add(:gross_unit_ht_cents, :invalid)
        return
      end
      if discount_unit_ht_cents && discount_percent
        errors.add(:base, :invalid)
        return
      end
      if discount_unit_ht_cents && (!discount_unit_ht_cents.is_a?(Integer) ||
          !discount_unit_ht_cents.between?(0, gross_unit_ht_cents))
        errors.add(:discount_unit_ht_cents, :invalid)
        return
      end
      rate = product&.tax_rate_percent
      unless FiscalRate.valid?(rate) && FiscalRate.valid_treatment?(rate, product.tax_treatment) &&
          FiscalRate.valid_reference?(rate, product.tax_legal_reference)
        errors.add(:product, :invalid)
        return
      end
      if discount_percent && (!discount_percent.is_a?(BigDecimal) || !discount_percent.finite? ||
          !discount_percent.between?(0, 100) || (discount_percent * 10_000).frac.nonzero?)
        errors.add(:discount_percent, :invalid)
        return
      end

      discount = if discount_unit_ht_cents
        discount_unit_ht_cents
      elsif discount_percent
        (BigDecimal(gross_unit_ht_cents) * discount_percent / 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
      else
        0
      end
      net_ht = gross_unit_ht_cents - discount
      if price_basis == "ht"
        errors.add(:price_cents, :invalid) unless price_cents == net_ht
      else
        converted = FiscalTtcConversion.call(amount_cents: price_cents, tax_rate_percent: rate,
          tax_treatment: product.tax_treatment, tax_legal_reference: product.tax_legal_reference)
        errors.add(:price_cents, :invalid) unless converted.fetch(:base_cents) == net_ht
      end
    rescue FiscalTtcConversion::Invalid, FiscalTtcConversion::Unreconstructible
      errors.add(:price_cents, :invalid)
    end
end

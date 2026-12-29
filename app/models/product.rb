# == Schema Information
#
# Table name: products
#
#  id                  :bigint           not null, primary key
#  available           :boolean          default(TRUE), not null
#  category            :string
#  code                :string(100)
#  description         :text
#  minimum_quantity    :decimal(12, 3)
#  moderation_status   :string           default("none"), not null
#  name                :string           not null
#  origin              :string
#  published           :boolean          default(FALSE), not null
#  quantity_step       :decimal(12, 3)
#  tax_legal_reference :text
#  tax_rate_percent    :decimal(7, 4)
#  tax_treatment       :string
#  unit                :string
#  unit_code           :string
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  product_category_id :bigint
#  shop_id             :bigint           not null
#
# Indexes
#
#  index_products_on_id_and_shop_id         (id,shop_id) UNIQUE
#  index_products_on_product_category_id    (product_category_id)
#  index_products_on_shop_id                (shop_id)
#  index_products_on_shop_id_and_code       (shop_id,code) UNIQUE WHERE (code IS NOT NULL)
#  index_products_on_shop_id_and_published  (shop_id,published)
#
# Foreign Keys
#
#  fk_rails_...  (product_category_id => product_categories.id) ON DELETE => restrict
#  fk_rails_...  (shop_id => shops.id)
#
class Product < ApplicationRecord
  include FiscalTaxMetadata

  CODE_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9._\/-]{0,99}\z/
  CODE_UNIQUE_INDEX = "index_products_on_shop_id_and_code"

  acts_as_tenant :shop
  belongs_to :product_category, optional: true
  has_many :moderation_events, class_name: "ProductModerationEvent", dependent: :restrict_with_error
  has_many :shop_media, class_name: "ShopMedia", dependent: :restrict_with_error
  has_many :price_rules, class_name: "ProductPriceRule", dependent: :restrict_with_error
  has_one :inventory, class_name: "ProductInventory", dependent: :restrict_with_error

  normalizes :code, with: ->(code) { code.gsub(/\A[ \t\r\n\f\v]+|[ \t\r\n\f\v]+\z/, "").presence }

  validates :code, format: { with: CODE_PATTERN }, allow_nil: true
  validates :code, uniqueness: { scope: :shop_id }, if: -> { code.present? && CODE_PATTERN.match?(code) }
  validates :name, presence: true, length: { maximum: 200 }
  validates :description, length: { maximum: 10_000 }
  validates :category, :origin, :unit, length: { maximum: 200 }
  validates :moderation_status, inclusion: { in: %w[none correction_requested suspended] }
  validates :unit_code, inclusion: { in: UnitOfMeasure.codes }, allow_nil: true
  validate :valid_quantity_configuration
  validate :tax_change_requires_price_rule_replacement
  validate :unit_code_change_safe
  validate :cannot_publish_while_suspended
  validate :active_product_category_on_assignment
  validate :code_cannot_change
  validate :code_is_not_reserved
  before_save :lock_existing_code
  before_save :lock_product_category_on_assignment
  after_save :reserve_initial_code

  scope :visible_in_catalog, -> {
    joins(:shop).where(published: true, shops: { closed_at: nil }).where.not(moderation_status: "suspended")
  }

  def moderate!(actor:, measure: nil, category: nil, reason: nil, corrections: nil)
    unless actor&.platform_admin? && Current.session&.user_id == actor.id && Current.session.mfa_verified_at.present? && shop.user_id != actor.id
      raise Pundit::NotAuthorizedError
    end

    with_lock do
      if moderation_status == "suspended" && measure != "suspended"
        errors.add(:moderation_status, :invalid)
        raise ActiveRecord::RecordInvalid, self
      end
      moderation_events.where(closed_at: nil).update_all(closed_at: Time.current)

      event = moderation_events.create!(
        shop: shop, actor: actor, measure: measure, category: category,
        reason: reason.to_s.strip, corrections: corrections.to_s.strip
      )
      update!(moderation_status: event.measure)
      event
    end
  end

  def order_quantity_valid?(quantity)
    ExactQuantity.valid_for_product?(self, quantity)
  end

  def orderable_configuration?(active_price_rules: nil)
    return false unless unit_code.present? && minimum_quantity.present? && quantity_step.present?
    return price_rules.active.where(customer_type: nil, minimum_quantity: nil).exists? if active_price_rules.nil?

    ProductPricing.validate_active_rules!(product: self, rules: active_price_rules)
    active_price_rules.any? { |rule| rule.customer_type.nil? && rule.minimum_quantity.nil? }
  end

  def sellable?(active_price_rules: nil)
    orderable_configuration?(active_price_rules:) && available? && published? && moderation_status != "suspended" && shop.closed_at.nil?
  end

  def with_explicit_price_rule_replacement
    @explicit_price_rule_replacement = true
    yield
  ensure
    @explicit_price_rule_replacement = false
  end

  def price_for(customer_type:, quantity:, active_price_rules: nil)
    ProductPricing.price_for(product: self, customer_type: customer_type, quantity: quantity, active_price_rules: active_price_rules)
  end

  def minimum_quantity=(value)
    super(normalize_quantity_input(value))
  end

  def quantity_step=(value)
    super(normalize_quantity_input(value))
  end

  private
    def tax_change_requires_price_rule_replacement
      return unless persisted? && !@explicit_price_rule_replacement
      return unless will_save_change_to_tax_rate_percent? || will_save_change_to_tax_treatment? ||
        will_save_change_to_tax_legal_reference?
      has_active_ttc_rules = ActsAsTenant.with_tenant(shop) do
        price_rules.active.where(price_basis: "ttc").exists?
      end
      return unless has_active_ttc_rules

      errors.add(:tax_rate_percent, :price_rules_require_replacement)
    end

    def code_is_not_reserved
      return unless will_save_change_to_code? && code.present? && CODE_PATTERN.match?(code)

      reservation = ProductCodeReservation.find_by(shop_id: shop_id, code: code)
      errors.add(:code, :taken) if reservation && reservation.product_id != id
    end

    def reserve_initial_code
      return unless saved_change_to_code? && code_before_last_save.nil? && code.present?

      ProductCodeReservation.create!(shop_id: shop_id, product: self, code: code)
    end

    def code_cannot_change
      return unless persisted? && will_save_change_to_code? && code_in_database.present?

      errors.add(:code, :immutable)
    end

    def lock_existing_code
      return unless persisted? && will_save_change_to_code?

      stored_code = self.class.where(id: id, shop_id: shop_id_in_database).lock.pick(:code)
      return if stored_code.nil? || stored_code == code

      errors.add(:code, :immutable)
      raise ActiveRecord::RecordInvalid, self
    end

    def active_product_category_on_assignment
      return unless product_category_id.present? && will_save_change_to_product_category_id?

      unless ProductCategory.active.exists?(id: product_category_id)
        errors.add(:product_category, :inactive)
      end
    end

    def lock_product_category_on_assignment
      return unless product_category_id.present? && will_save_change_to_product_category_id?

      # Keep the category locked until the product save commits, including validation-free saves.
      category = ProductCategory.lock.find_by(id: product_category_id)
      unless category && category.archived_at.nil?
        errors.add(:product_category, :inactive)
        throw :abort
      end
    end

    def valid_quantity_configuration
      return if unit_code.blank? && minimum_quantity.blank? && quantity_step.blank?

      errors.add(:unit_code, :blank) if unit_code.blank?
      errors.add(:minimum_quantity, :blank) if minimum_quantity.blank?
      errors.add(:quantity_step, :blank) if quantity_step.blank?
      return if unit_code.blank? || minimum_quantity.blank? || quantity_step.blank?

      unless order_quantity_valid?(minimum_quantity)
        errors.add(:minimum_quantity, :invalid)
      end
      unless ExactQuantity.parse(quantity_step, fractional: UnitOfMeasure.fractional?(unit_code)).positive?
        errors.add(:quantity_step, :invalid)
      end
    rescue ExactQuantity::Invalid
      errors.add(:minimum_quantity, :invalid)
    end

    def normalize_quantity_input(value)
      return if value.blank?

      ExactQuantity.parse(value).to_s("F")
    rescue ExactQuantity::Invalid
      nil
    end

    def unit_code_change_safe
      return unless persisted? && will_save_change_to_unit_code? && unit_code_in_database.present?

      if inventory.present? || price_rules.where.not(minimum_quantity: nil).exists?
        errors.add(:unit_code, :invalid)
      end
    end

    def cannot_publish_while_suspended
      errors.add(:published, :invalid) if moderation_status == "suspended" && published_change_to_be_saved == [ false, true ]
    end
end

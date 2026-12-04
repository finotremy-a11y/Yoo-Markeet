class ProductImportSnapshot
  class Changed < StandardError; end

  PRODUCT_FIELDS = %w[name description product_category_id unit unit_code minimum_quantity quantity_step published available moderation_status].freeze
  INVENTORY_FIELDS = %w[id on_hand_quantity reserved_quantity allocated_quantity low_stock_threshold].freeze
  PRICE_FIELDS = %w[id customer_type minimum_quantity price_cents].freeze

  def self.capture(rows)
    names = rows.map { |row| row.fetch("category") }.uniq
    categories = ProductCategory.active.where(name: names).order(:id).lock.index_by(&:name)
    raise Changed unless categories.size == names.size

    products = Product.where(code: rows.map { |row| row.fetch("code") }).order(:id).lock.index_by(&:code)
    previous_categories = ProductCategory.where(id: products.values.filter_map(&:product_category_id)).pluck(:id, :name).to_h
    ids = products.values.map(&:id)
    inventories = ProductInventory.where(product_id: ids).order(:product_id).lock.index_by(&:product_id)
    prices = ProductPriceRule.active.where(product_id: ids).order(:product_id, :id).lock.group_by(&:product_id)

    rows.map do |row|
      product = products[row.fetch("code")]
      {
        "category_id" => categories.fetch(row.fetch("category")).id,
        "product_id" => product&.id,
        "product" => product && serialize(product, PRODUCT_FIELDS),
        "previous_category_name" => product && previous_categories[product.product_category_id],
        "inventory" => product && inventories[product.id] && serialize(inventories[product.id], INVENTORY_FIELDS),
        "prices" => product ? prices.fetch(product.id, []).map { |price| serialize(price, PRICE_FIELDS) } : []
      }
    end
  end

  def self.serialize(record, fields)
    fields.index_with do |field|
      value = record.public_send(field)
      value.is_a?(BigDecimal) ? value.to_s("F") : value
    end
  end
  private_class_method :serialize
end

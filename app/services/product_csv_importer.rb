require "csv"

class ProductCsvImporter
  MAX_FILE_SIZE = 2.megabytes
  MAX_ROWS = 500
  REQUIRED_HEADERS = %w[name unit base_price].freeze
  ALLOWED_HEADERS = %w[name description category origin unit unit_code minimum_quantity quantity_step base_price].freeze
  Result = Struct.new(:created_count, :unresolved_count, keyword_init: true)

  class Invalid < StandardError; end

  def self.call(file:, shop:, actor:)
    new(file:, shop:, actor:).call
  end

  def initialize(file:, shop:, actor:)
    @file = file
    @shop = shop
    @actor = actor
  end

  def call
    raise Invalid, "Invalid CSV upload" unless @file.respond_to?(:size) && @file.respond_to?(:read)
    raise Invalid, "CSV file is too large" if @file.size > MAX_FILE_SIZE
    raise Pundit::NotAuthorizedError unless @actor&.active? && Current.session&.user_id == @actor.id &&
      ActsAsTenant.current_tenant&.id == @shop.id &&
      (@shop.user_id == @actor.id || ShopAccess.staff_allows?(user: @actor, shop: @shop, permission: :catalog))

    @file.rewind if @file.respond_to?(:rewind)
    content = @file.read.dup.force_encoding(Encoding::UTF_8)
    raise Invalid, "CSV file is not valid UTF-8" unless content.valid_encoding?
    content.delete_prefix!("\uFEFF")
    csv = CSV.parse(content, headers: true, skip_blanks: true)
    raise Invalid, "CSV headers are missing" unless csv.headers
    headers = csv.headers.compact.map { |header| header.strip.downcase }
    raise Invalid, "Invalid CSV headers" unless headers.uniq == headers && (REQUIRED_HEADERS - headers).empty? &&
      (headers - ALLOWED_HEADERS).empty?

    rows = csv.each_with_index.map do |row, index|
      raise Invalid, "CSV row #{index + 2} has an invalid number of fields" unless row.fields.length == headers.length

      headers.zip(row.fields).to_h
    end.reject { |row| row.values.all?(&:blank?) }
    raise Invalid, "CSV row count is invalid" if rows.empty? || rows.length > MAX_ROWS

    unresolved_count = 0
    Product.transaction(requires_new: true) do
      @actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session.id, user_id: @actor.id)
      raise Pundit::NotAuthorizedError unless @actor.active? && session&.resume!

      ShopSelection.verify_locked_context!(session)
      Current.session = session
      @shop.lock!
      raise Pundit::NotAuthorizedError unless ProductPolicy.new(@actor, Product.new(shop: @shop)).create?

      names = rows.filter_map { |row| row["category"]&.strip.presence }.uniq
      categories = ProductCategory.active.where(name: names).order(:id).lock.index_by(&:name)
      rows.each_with_index do |row, index|
        begin
          name = row["category"]&.strip.presence
          category = categories[name] if name
          raise ArgumentError, "Unknown or archived category" if name && !category

          product = create_product!(row, category:)
          unresolved_count += 1 if product.unit_code.blank?
        rescue ActiveRecord::RecordInvalid, ArgumentError
          raise Invalid, "CSV row #{index + 2} is invalid"
        end
      end
    end

    Result.new(created_count: rows.length, unresolved_count: unresolved_count)
  rescue CSV::MalformedCSVError, EncodingError
    raise Invalid, "CSV file cannot be parsed"
  end

  private
    def create_product!(row, category:)
      legacy_unit = row["unit"].to_s.strip
      explicit_code = row["unit_code"].to_s.strip.presence
      normalized_legacy = UnitOfMeasure.normalize_legacy(legacy_unit)
      if explicit_code && !UnitOfMeasure.codes.include?(explicit_code)
        raise ArgumentError, "Unknown unit code"
      end
      if explicit_code && normalized_legacy && explicit_code != normalized_legacy
        raise ArgumentError, "Conflicting unit values"
      end
      unit_code = explicit_code || normalized_legacy
      attributes = {
        shop: @shop, name: row["name"], description: row["description"],
        product_category: category, origin: row["origin"], unit: legacy_unit.presence,
        unit_code: unit_code, published: false
      }
      if unit_code.present?
        attributes[:minimum_quantity] = row["minimum_quantity"]
        attributes[:quantity_step] = row["quantity_step"]
      end

      product = Product.create!(attributes)
      if row["base_price"].present?
        ProductPricing.replace_rules!(product:, values: { "base" => row["base_price"] }, actor: @actor)
      end
      product
    end
end

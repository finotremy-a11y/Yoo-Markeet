require "csv"

class ProductCsvPrevalidator
  MAX_FILE_SIZE = ProductCsvImporter::MAX_FILE_SIZE
  MAX_ROWS = ProductCsvImporter::MAX_ROWS
  HEADERS = %w[code name description category base_price unit minimum_quantity quantity_step].freeze
  REQUIRED_FIELDS = (HEADERS - [ "description" ]).freeze

  Error = Data.define(:row, :field, :code)
  Result = Data.define(:errors) do
    def valid?
      errors.empty?
    end
  end
  Analysis = Data.define(:rows, :errors) do
    def valid?
      errors.empty?
    end
  end

  def self.call(file:, shop: ActsAsTenant.current_tenant)
    Result.new(errors: analyze(file:, shop:).errors)
  end

  def self.analyze(file:, shop: ActsAsTenant.current_tenant)
    new(file, shop:).call
  end

  def initialize(file, shop: ActsAsTenant.current_tenant)
    @file = file
    @shop = shop
    @errors = []
  end

  def call
    return failure(:invalid_file) unless @file.respond_to?(:read)

    @file.rewind if @file.respond_to?(:rewind)
    content = @file.read(MAX_FILE_SIZE + 1)
    content = "" if content.nil?
    return failure(:invalid_file) unless content.is_a?(String)
    return failure(:file_too_large) if content.bytesize > MAX_FILE_SIZE

    content = content.dup.force_encoding(Encoding::UTF_8)
    return failure(:invalid_encoding) unless content.valid_encoding?
    return failure(:invalid_content) if content.include?("\0")

    content.delete_prefix!("\uFEFF")
    csv = CSV.new(content, col_sep: ";")
    raw_headers = csv.shift
    return failure(:missing_headers) if raw_headers.nil? || raw_headers.empty?

    headers = raw_headers.map { |header| header.to_s.strip.downcase }
    return failure(:duplicate_columns) if headers.uniq != headers
    return failure(:unknown_columns) if (headers - HEADERS).any?
    return failure(:missing_columns) if (HEADERS - headers).any?

    rows = []
    row_count = 0
    csv.each.with_index(2) do |fields, row_number|
      next if fields.empty? || (fields.size == 1 && fields.first.blank?)
      row_count += 1
      return failure(:invalid_row_count) if row_count > MAX_ROWS

      if fields.size != headers.size
        add_error(row_number, nil, :invalid_column_count)
      else
        rows << [ row_number, headers.zip(fields.map { |value| value.to_s.strip }).to_h ]
      end
    end
    return failure(:invalid_row_count) if rows.empty? && @errors.empty?

    categories = ProductCategory.active.where(name: rows.map { |_, row| row["category"] }.uniq).pluck(:name).to_set
    codes = Hash.new { |hash, key| hash[key] = [] }
    rows.each do |row_number, row|
      validate_row(row_number, row, categories)
      codes[row["code"]] << row_number if row["code"].present?
    end
    codes.each_value do |numbers|
      numbers.each { |number| add_error(number, "code", :duplicate) } if numbers.size > 1
    end
    if @shop
      raise Pundit::NotAuthorizedError unless ActsAsTenant.current_tenant&.id == @shop.id

      reserved = ProductCodeReservation.where(shop_id: @shop.id, code: codes.keys)
        .where.not(code: Product.where(shop_id: @shop.id).where.not(code: nil).select(:code)).pluck(:code).to_set
      rows.each { |number, row| add_error(number, "code", :retired) if reserved.include?(row["code"]) }
    end

    Analysis.new(rows: rows.freeze, errors: @errors.freeze)
  rescue CSV::MalformedCSVError, EncodingError
    failure(:malformed_csv)
  end

  private
    def validate_row(number, row, categories)
      REQUIRED_FIELDS.each { |field| add_error(number, field, :blank) if row[field].blank? }
      if row["code"].present? && !Product::CODE_PATTERN.match?(row["code"])
        add_error(number, "code", :invalid)
      end
      add_error(number, "name", :too_long) if row["name"].length > 200
      add_error(number, "description", :too_long) if row["description"].length > 10_000
      if row["category"].present? && !categories.include?(row["category"])
        add_error(number, "category", :unknown_or_archived)
      end
      validate_price(number, row["base_price"]) if row["base_price"].present?

      unit = row["unit"]
      unit_code = unit if UnitOfMeasure.codes.include?(unit)
      unit_code ||= UnitOfMeasure.normalize_legacy(unit)
      add_error(number, "unit", :unknown) if unit.present? && unit_code.nil?

      %w[minimum_quantity quantity_step].each do |field|
        next if row[field].blank?

        begin
          quantity = ExactQuantity.parse(row[field], fractional: unit_code.nil? || UnitOfMeasure.fractional?(unit_code))
          add_error(number, field, :invalid) unless quantity.positive?
        rescue ExactQuantity::Invalid
          add_error(number, field, :invalid)
        end
      end
    end

    def validate_price(number, value)
      ProductPricing.parse_price_cents(value)
    rescue ArgumentError
      add_error(number, "base_price", :invalid)
    end

    def add_error(row, field, code)
      @errors << Error.new(row:, field:, code:)
    end

    def failure(code)
      Analysis.new(rows: [].freeze, errors: [ Error.new(row: nil, field: nil, code:) ].freeze)
    end
end

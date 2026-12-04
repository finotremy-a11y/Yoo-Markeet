require "digest"
require "json"
require "stringio"

class ProductImportWorkflow
  PAGE_SIZE = 20
  LIFETIME = 30.minutes
  class Invalid < StandardError
    attr_reader :errors

    def initialize(errors)
      @errors = errors
      super("Invalid import")
    end
  end
  class Changed < StandardError; end
  class Unavailable < StandardError; end

  def self.prepare!(file:, shop:, actor:)
    with_context(shop, actor) do
      analysis = ProductCsvPrevalidator.analyze(file:, shop:)
      raise Invalid, analysis.errors unless analysis.valid?

      rows = analysis.rows.map { |number, values| { "number" => number, "values" => values } }
      snapshots = ProductImportSnapshot.capture(rows.map { |row| row.fetch("values") })
      errors = rows.zip(snapshots).flat_map do |row, snapshot|
        row["snapshot"] = snapshot
        begin
          validate_product!(row.fetch("values"), snapshot, shop, row.fetch("number"))
          []
        rescue Invalid => error
          error.errors
        end
      end
      raise Invalid, errors unless errors.empty?
      token = SecureRandom.urlsafe_base64(32)
      preview = ProductImportPreview.create!(
        shop: shop, user: actor, session: Current.session, token_digest: Digest::SHA256.hexdigest(token),
        payload: JSON.generate("rows" => rows), page_count: (rows.size + PAGE_SIZE - 1) / PAGE_SIZE,
        visited_pages: 1, expires_at: LIFETIME.from_now
      )
      page_result(preview, token, 1)
    end
  rescue ProductImportSnapshot::Changed
    raise Changed
  end

  def self.review!(token:, page:, shop:, actor:)
    with_context(shop, actor) do
      preview = lookup!(token, shop, actor)
      raise Unavailable unless preview.state == "pending" && preview.expires_at > Time.current
      page = parse_page!(page, preview)
      raise Unavailable if page > preview.visited_pages + 1

      preview.update!(visited_pages: [ page, preview.visited_pages ].max)
      page_result(preview, token, page)
    end
  end

  def self.confirm!(token:, shop:, actor:)
    with_context(shop, actor) do
      preview = lookup!(token, shop, actor)
      if preview.state == "confirmed"
        raise Unavailable unless preview.receipt_expires_at > Time.current
        next [ preview.created_count, preview.updated_count ]
      end
      raise Unavailable unless preview.expires_at > Time.current && preview.visited_pages == preview.page_count

      rows = JSON.parse(preview.payload).fetch("rows")
      values = rows.map { |row| row.fetch("values") }
      csv = CSV.generate(col_sep: ";") do |output|
        output << ProductCsvPrevalidator::HEADERS
        values.each { |row| output << ProductCsvPrevalidator::HEADERS.map { |key| row.fetch(key) } }
      end
      raise Changed unless ProductCsvPrevalidator.call(file: StringIO.new(csv), shop:).valid?

      snapshots = ProductImportSnapshot.capture(values)
      raise Changed unless snapshots == rows.map { |row| row.fetch("snapshot") }

      created = 0
      rows.each do |row|
        data = row.fetch("values")
        snapshot = row.fetch("snapshot")
        product = validate_product!(data, snapshot, shop, row.fetch("number"))
        created += 1 if product.new_record?
        ProductCategorySelection.save!(product: product, actor: actor, category_id: snapshot.fetch("category_id"))
        ProductPricing.replace_base!(product: product, value: data.fetch("base_price"), actor: actor)
      end
      preview.update!(state: "confirmed", payload: nil, created_count: created,
        updated_count: rows.size - created, receipt_expires_at: LIFETIME.from_now)
      [ created, rows.size - created ]
    end
  rescue ProductImportSnapshot::Changed, ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique, Invalid
    raise Changed
  end

  def self.with_context(shop, actor)
    unless Rails.configuration.x.product_import_preview_enabled && actor&.active? &&
        Current.session&.user_id == actor.id && ActsAsTenant.current_tenant&.id == shop.id
      raise Pundit::NotAuthorizedError
    end
    ProductImportPreview.transaction(requires_new: true) do
      actor.lock!("FOR NO KEY UPDATE")
      session = Session.lock.find_by(id: Current.session.id, user_id: actor.id)
      raise Pundit::NotAuthorizedError unless actor.active? && session&.resume!

      ShopSelection.verify_locked_context!(session)
      Current.session = session
      shop.lock!
      raise Pundit::NotAuthorizedError unless ProductPolicy.new(actor, Product.new(shop: shop)).create?

      yield
    end
  end
  private_class_method :with_context

  def self.lookup!(token, shop, actor)
    raise Unavailable unless token.is_a?(String) && token.match?(/\A[A-Za-z0-9_-]{43}\z/)

    ProductImportPreview.lock.find_by!(
      shop: shop, user: actor, session: Current.session, token_digest: Digest::SHA256.hexdigest(token)
    )
  rescue ActiveRecord::RecordNotFound
    raise Unavailable
  end
  private_class_method :lookup!

  def self.parse_page!(page, preview)
    raise Unavailable unless page.is_a?(String) && page.match?(/\A[1-9]\d{0,3}\z/)

    number = page.to_i
    raise Unavailable if number > preview.page_count
    number
  end
  private_class_method :parse_page!

  def self.page_result(preview, token, page)
    rows = JSON.parse(preview.payload).fetch("rows")
    { token: token, page: page, pages: preview.page_count, visited: preview.visited_pages,
      rows: rows.slice((page - 1) * PAGE_SIZE, PAGE_SIZE) }
  end
  private_class_method :page_result

  def self.validate_product!(data, snapshot, shop, number)
    product = snapshot["product_id"] ? Product.find(snapshot.fetch("product_id")) : Product.new(shop: shop)
    unit = data.fetch("unit")
    unit_code = UnitOfMeasure.codes.include?(unit) ? unit : UnitOfMeasure.normalize_legacy(unit)
    product.assign_attributes(name: data.fetch("name"), description: data.fetch("description").presence,
      product_category_id: snapshot.fetch("category_id"), unit_code: unit_code,
      minimum_quantity: data.fetch("minimum_quantity"), quantity_step: data.fetch("quantity_step"))
    product.assign_attributes(code: data.fetch("code"), unit: unit) if product.new_record?
    unless product.valid?
      raise Invalid, [ ProductCsvPrevalidator::Error.new(row: number, field: nil, code: :product_invalid) ]
    end
    snapshot.fetch("prices").each do |price|
      next unless price["minimum_quantity"]
      unless product.order_quantity_valid?(price.fetch("minimum_quantity"))
        raise Invalid, [ ProductCsvPrevalidator::Error.new(row: number, field: nil, code: :product_invalid) ]
      end
    end
    product
  end
  private_class_method :validate_product!
end

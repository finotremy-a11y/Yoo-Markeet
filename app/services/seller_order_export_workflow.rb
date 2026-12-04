require "csv"

class SellerOrderExportWorkflow
  LIFETIME = 24.hours
  MAX_DAYS = 90
  MAX_ORDERS = 5_000
  TIME_ZONE = "Europe/Paris"

  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super("Order export rejected: #{code}")
    end
  end

  def self.default_dates
    today = Time.current.in_time_zone(TIME_ZONE).to_date
    [ today - 29.days, today ]
  end

  def self.create!(shop:, actor:, from:, to:, format: "csv")
    first, last = dates!(from, to)
    with_context(shop, actor) do
      raise Invalid, :invalid_format unless %w[csv pdf].include?(format)

      start_time = first.in_time_zone(TIME_ZONE).beginning_of_day
      end_time = (last + 1.day).in_time_zone(TIME_ZONE).beginning_of_day
      orders = SellerOrderPolicy::Scope.new(actor, Order).resolve
        .where(shop_id: shop.id, anonymized_at: nil, created_at: start_time...end_time)
        .includes(:shop).order(:created_at, :id).limit(MAX_ORDERS + 1).lock.to_a
      raise Invalid, :too_many if orders.size > MAX_ORDERS

      authorize_orders!(actor, orders)
      columns = %w[id created_at status].map { I18n.t("seller_order_export.columns.#{it}") }
      rows = orders.map do |order|
        [ order.id.to_s, order.created_at.in_time_zone(TIME_ZONE).iso8601, I18n.t("orders.statuses.#{order.status}") ]
      end
      data = if format == "pdf"
        PrivateExportPdf.render(title: I18n.t("seller_order_export.title"), columns: columns, rows: rows)
      else
        CSV.generate(col_sep: ";", row_sep: "\r\n", encoding: Encoding::UTF_8) do |output|
          output << columns
          rows.each { output << it }
        end
      end
      access = Current.shop_access
      permission_ids = SellerExportContext.permission_snapshot(access, "orders")
      export = SellerOrderExport.create!(
        shop: shop, user: actor, session: Current.session, shop_context_version: Current.session.shop_context_version,
        membership_id: access.staff? ? access.membership.id : nil,
        orders_permission_id: permission_ids["orders"], exports_permission_id: permission_ids["exports"],
        source_count: orders.size, expires_at: LIFETIME.from_now
      )
      PrivateExportFileUpload.call!(export: export, data: data, filename: "commandes.#{format}",
        content_type: format == "pdf" ? "application/pdf" : "text/csv", domain: "orders")
      orders.each_slice(1_000) do |batch|
        SellerOrderExportItem.insert_all!(batch.map do |order|
          { shop_id: shop.id, seller_order_export_id: export.id, order_id: order.id }
        end)
      end
      SellerOrderExportEvent.create!(shop: shop, actor: actor, kind: "orders_#{format}")
      export.update!(ready_at: Time.current)
      export
    end
  rescue PrivateExportPdf::UnsupportedCharacter
    raise Invalid, :unsupported_character
  end

  def self.download!(id:, shop:, actor:, with_format: false)
    with_context(shop, actor) do
      export = SellerOrderExport.lock.find_by!(id: id, shop_id: shop.id, user_id: actor.id, session_id: Current.session.id)
      raise Invalid, :unavailable if !export.ready_at || export.invalidated_at || export.expires_at <= Time.current ||
        export.shop_context_version != Current.session.shop_context_version ||
        !SellerExportContext.same_permissions?(export, Current.shop_access, "orders")

      ids = SellerOrderExportItem.where(seller_order_export_id: export.id).pluck(:order_id)
      raise Invalid, :unavailable unless ids.size == export.source_count

      orders = SellerOrderPolicy::Scope.new(actor, Order).resolve.where(shop_id: shop.id, id: ids, anonymized_at: nil)
        .includes(:shop).order(:id).lock.to_a
      raise Invalid, :unavailable unless orders.size == export.source_count && export.file.attached?

      authorize_orders!(actor, orders)
      format = { "text/csv" => "csv", "application/pdf" => "pdf" }[export.file.blob.content_type]
      raise Invalid, :unavailable unless format

      data = export.file.download
      if format == "csv"
        data.force_encoding(Encoding::UTF_8)
        raise Invalid, :unavailable unless data.valid_encoding?
      end

      with_format ? [ data, format ] : data
    end
  rescue ActiveStorage::FileNotFoundError => error
    Rails.error.report(error, handled: true, context: { export_domain: "orders" })
    raise Invalid, :unavailable
  end

  def self.with_context(shop, actor)
    SellerExportContext.with(shop: shop, actor: actor,
      enabled: Rails.configuration.x.seller_order_export_enabled, policy: SellerOrderExportPolicy) { yield }
  end
  private_class_method :with_context

  def self.dates!(from, to)
    raise Invalid, :invalid_period unless from.is_a?(String) && to.is_a?(String) &&
      from.match?(/\A\d{4}-\d{2}-\d{2}\z/) && to.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    first = Date.iso8601(from)
    last = Date.iso8601(to)
    raise Invalid, :invalid_period if last < first || (last - first).to_i >= MAX_DAYS

    [ first, last ]
  rescue Date::Error
    raise Invalid, :invalid_period
  end
  private_class_method :dates!

  def self.authorize_orders!(actor, orders)
    ActiveRecord::Base.cache do
      orders.each { |order| raise Pundit::NotAuthorizedError unless SellerOrderPolicy.new(actor, order).show? }
    end
  end
  private_class_method :authorize_orders!
end

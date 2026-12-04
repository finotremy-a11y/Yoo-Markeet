require "csv"

class SellerProfessionalCustomerExportWorkflow
  LIFETIME = 24.hours
  MAX_CUSTOMERS = 5_000
  TIME_ZONE = "Europe/Paris"

  class Invalid < StandardError
    attr_reader :code

    def initialize(code)
      @code = code
      super("Professional customer export rejected: #{code}")
    end
  end

  def self.create!(shop:, actor:, format: "csv")
    with_context(shop, actor) do
      raise Invalid, :invalid_format unless %w[csv pdf].include?(format)

      customers = customer_scope(actor, shop).order(:id).limit(MAX_CUSTOMERS + 1).lock.to_a
      raise Invalid, :too_many if customers.size > MAX_CUSTOMERS

      authorize_customers!(actor, customers)
      columns = %w[id name reference created_at].map { I18n.t("seller_professional_customer_export.columns.#{it}") }
      rows = customers.map do |customer|
        [ customer.id.to_s, customer.name, customer.reference, customer.created_at.in_time_zone(TIME_ZONE).iso8601 ]
      end
      data = if format == "pdf"
        PrivateExportPdf.render(title: I18n.t("seller_professional_customer_export.title"), columns: columns, rows: rows)
      else
        CSV.generate(col_sep: ";", row_sep: "\r\n", encoding: Encoding::UTF_8) do |output|
          output << columns
          rows.each { |id, name, reference, created_at| output << [ id, text_cell(name), text_cell(reference), created_at ] }
        end
      end
      access = Current.shop_access
      permissions = SellerExportContext.permission_snapshot(access, "professional_customers")
      export = SellerProfessionalCustomerExport.create!(
        shop: shop, user: actor, session: Current.session, shop_context_version: Current.session.shop_context_version,
        membership_id: access.staff? ? access.membership.id : nil,
        professional_customers_permission_id: permissions["professional_customers"],
        exports_permission_id: permissions["exports"], source_count: customers.size, expires_at: LIFETIME.from_now
      )
      PrivateExportFileUpload.call!(export: export, data: data, filename: "clients-professionnels.#{format}",
        content_type: format == "pdf" ? "application/pdf" : "text/csv",
        domain: "professional_customers")
      customers.each_slice(1_000) do |batch|
        SellerProfessionalCustomerExportItem.insert_all!(batch.map do |customer|
          { shop_id: shop.id, seller_professional_customer_export_id: export.id,
            professional_customer_id: customer.id, source_updated_at: customer.updated_at }
        end)
      end
      SellerProfessionalCustomerExportEvent.create!(shop: shop, actor: actor, kind: "professional_customers_#{format}")
      export.update!(ready_at: Time.current)
      export
    end
  rescue PrivateExportPdf::UnsupportedCharacter
    raise Invalid, :unsupported_character
  end

  def self.download!(id:, shop:, actor:, with_format: false)
    with_context(shop, actor) do
      export = SellerProfessionalCustomerExport.lock.find_by!(id: id, shop_id: shop.id,
        user_id: actor.id, session_id: Current.session.id)
      raise Invalid, :unavailable if !export.ready_at || export.invalidated_at || export.expires_at <= Time.current ||
        export.shop_context_version != Current.session.shop_context_version ||
        !SellerExportContext.same_permissions?(export, Current.shop_access, "professional_customers")

      versions = export.items.pluck(:professional_customer_id, :source_updated_at).to_h
      customers = customer_scope(actor, shop).where(id: versions.keys).order(:id).lock.to_a
      raise Invalid, :unavailable unless versions.size == export.source_count &&
        customers.size == export.source_count && customers.all? { it.updated_at == versions[it.id] } && export.file.attached?

      authorize_customers!(actor, customers)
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
    Rails.error.report(error, handled: true, context: { export_domain: "professional_customers" })
    raise Invalid, :unavailable
  end

  def self.with_context(shop, actor)
    SellerExportContext.with(shop: shop, actor: actor,
      enabled: Rails.configuration.x.seller_professional_customer_export_enabled,
      policy: SellerProfessionalCustomerExportPolicy) { yield }
  end
  private_class_method :with_context

  def self.customer_scope(actor, shop)
    ProfessionalCustomerPolicy::Scope.new(actor, ProfessionalCustomer).resolve
      .available.where(shop_id: shop.id).select(:id, :shop_id, :name, :reference, :created_at, :updated_at, :archived_at)
      .includes(:shop)
  end
  private_class_method :customer_scope

  def self.authorize_customers!(actor, customers)
    ActiveRecord::Base.cache do
      customers.each { |customer| raise Pundit::NotAuthorizedError unless ProfessionalCustomerPolicy.new(actor, customer).show? }
    end
  end
  private_class_method :authorize_customers!

  def self.text_cell(value)
    return "" if value.nil?

    # Prefix every free-text cell: formula protection and textual references, including leading zeroes.
    "'#{value}"
  end
  private_class_method :text_cell
end

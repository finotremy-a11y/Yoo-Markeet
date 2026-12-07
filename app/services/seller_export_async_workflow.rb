require "csv"
require "stringio"
require "timeout"

class SellerExportAsyncWorkflow
  class Unavailable < StandardError; end

  MAX_ROWS = 5_000
  TIME_ZONE = "Europe/Paris"

  def self.run!(admission_id:, fencing_token:)
    raise Unavailable unless Rails.configuration.x.seller_export_async_admission_enabled == true &&
      Rails.configuration.x.seller_export_async_worker_enabled == true
    raise Unavailable if ApplicationRecord.connection.transaction_open?

    admission = ActsAsTenant.without_tenant {
      SellerExportRenderAdmission.find_by(id: admission_id, fencing_token: fencing_token)
    }
    return :obsolete unless admission
    return :disabled unless enabled?(admission.domain)

    claim = claim!(admission)
    return :duplicate unless claim

    execution = execution_proof
    phase = :capture
    snapshot = capture!(admission, claim)
    phase = :render
    execution[:render_stopped] = false
    begin
      data = render(admission, snapshot)
    ensure
      # Only this call stack can attest that the fixed synchronous renderer has unwound.
      execution[:render_stopped] = true
    end
    raise Unavailable unless same_execution?(execution)

    phase = :stage
    blob = stage!(admission, claim, data)
    raise Unavailable unless same_execution?(execution)

    phase = :publication
    publish!(admission, claim, snapshot, blob) do
      phase = :journal
      raise Unavailable unless same_execution?(execution)
    end
    :published
  rescue StandardError => error
    if claim
      begin
        finalize_failure!(admission, claim, error, execution,
          release: certain_failure?(error, phase) && same_execution?(execution))
      rescue StandardError => finalization_error
        # Uncertain persistence still retains the admission and its unique claim.
        Rails.logger.error("seller_export_async.finalization_failed error=#{finalization_error.class.name}")
      end
      Rails.logger.error("seller_export_async.blocked error=#{error.class.name}")
      raise Unavailable, cause: nil
    end
    raise
  end

  def self.execution_proof
    nonce = SecureRandom.uuid
    ApplicationRecord.connection.select_value(ApplicationRecord.sanitize_sql_array([
      "SELECT set_config('seller_export.worker_nonce', ?, false)", nonce
    ]))
    connection = ApplicationRecord.connection.raw_connection
    { process: Process.pid, thread: Thread.current, connection: connection,
      backend: connection.backend_pid, nonce: nonce, render_stopped: true }
  end
  private_class_method :execution_proof

  def self.certain_failure?(error, phase)
    while error
      return false if error.is_a?(Timeout::Error) || error.is_a?(IO::TimeoutError)

      known = [ Unavailable, Pundit::NotAuthorizedError, ShopSelection::StaleContext,
        ShopSelection::InvalidSelection, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid,
        PrivateExportPdf::UnsupportedCharacter ].any? { error.is_a?(it) }
      known ||= phase == :journal && error.is_a?(IOError)
      return false unless known

      error = error.cause
    end
    true
  end
  private_class_method :certain_failure?

  def self.same_execution?(execution)
    execution && execution[:process] == Process.pid && execution[:thread] == Thread.current &&
      execution[:render_stopped] && execution[:connection].status == PG::CONNECTION_OK &&
      execution[:connection].equal?(ApplicationRecord.connection.raw_connection) &&
      execution[:connection].backend_pid == execution[:backend] &&
      ApplicationRecord.connection.select_value("SELECT current_setting('seller_export.worker_nonce', true)") == execution[:nonce]
  rescue StandardError
    false
  end
  private_class_method :same_execution?

  def self.finalize_failure!(admission, claim, error, execution, release:)
    raise Unavailable if ApplicationRecord.connection.transaction_open?

    ActsAsTenant.without_tenant do
      ApplicationRecord.transaction(isolation: :read_committed) do
        verify_claim!(admission, claim)
        release &&= same_execution?(execution)
        now = Time.current.round(6)
        update_claim!(claim, failed_at: now, failure_class: error.class.name)
        if release
          raise Unavailable unless same_execution?(execution)

          release!(admission, claim, now)
          raise Unavailable unless same_execution?(execution)
        end
      end
    end
  end
  private_class_method :finalize_failure!

  def self.claim!(admission)
    ActsAsTenant.without_tenant do
      ApplicationRecord.transaction do
        admission = SellerExportRenderAdmission.lock.find_by!(id: admission.id, fencing_token: admission.fencing_token)
        next if SellerExportRenderClaim.exists?(seller_export_render_admission_id: admission.id)

        SellerExportRenderClaim.create!(shop_id: admission.shop_id, seller_export_render_admission: admission,
          fencing_token: admission.fencing_token, owner_token: SecureRandom.uuid)
      end
    end
  end
  private_class_method :claim!

  def self.capture!(admission, claim)
    with_context(admission, isolation: :repeatable_read) do |shop, actor|
      verify_claim!(admission, claim)
      sources = source_scope(admission, shop, actor).limit(MAX_ROWS + 1).lock.to_a
      raise Unavailable if sources.size > MAX_ROWS

      authorize_sources!(admission, actor, sources)
      at = Time.current.round(6)
      columns = column_keys(admission).map { I18n.t("#{locale_key(admission)}.columns.#{it}") }
      rows = sources.map do |source|
        if admission.domain == "orders"
          [ source.id.to_s, source.created_at.in_time_zone(TIME_ZONE).iso8601, I18n.t("orders.statuses.#{source.status}") ]
        else
          [ source.id.to_s, source.name, source.reference, source.created_at.in_time_zone(TIME_ZONE).iso8601 ]
        end
      end
      snapshot = { at: at, columns: columns.freeze, rows: rows.map(&:freeze).freeze,
        versions: sources.to_h { [ it.id, it.updated_at ] }.freeze }.freeze
      update_claim!(claim, captured_at: at)
      snapshot
    end
  end
  private_class_method :capture!

  def self.render(admission, snapshot)
    raise Unavailable if ApplicationRecord.connection.transaction_open?

    if admission.format == "pdf"
      title = "#{I18n.t("#{locale_key(admission)}.title")}\n#{snapshot[:at].in_time_zone(TIME_ZONE).iso8601}"
      PrivateExportPdf.render(title: title, columns: snapshot[:columns], rows: snapshot[:rows])
    else
      CSV.generate(col_sep: ";", row_sep: "\r\n", encoding: Encoding::UTF_8) do |output|
        output << snapshot[:columns]
        snapshot[:rows].each do |row|
          if admission.domain == "professional_customers"
            id, name, reference, created_at = row
            output << [ id, "'#{name}", reference.nil? ? "" : "'#{reference}", created_at ]
          else
            output << row
          end
        end
      end
    end
  end
  private_class_method :render

  def self.stage!(admission, claim, data)
    raise Unavailable if ApplicationRecord.connection.transaction_open?

    io = StringIO.new(data)
    blob = ActiveStorage::Blob.build_after_unfurling(io: io, filename: "#{basename(admission)}.#{admission.format}",
      content_type: admission.format == "pdf" ? "application/pdf" : "text/csv",
      identify: false, metadata: { analyzed: true })
    raise Unavailable if blob.service.public?

    with_context(admission) do
      verify_claim!(admission, claim)
      blob.save!
      update_claim!(claim, blob_id: blob.id, staged_blob_key: blob.key)
    end
    blob.upload_without_unfurling(io)
    blob
  end
  private_class_method :stage!

  def self.publish!(admission, claim, snapshot, blob)
    with_context(admission) do |shop, actor|
      locked_claim = verify_claim!(admission, claim)
      raise Unavailable unless locked_claim.blob_id == blob.id && locked_claim.captured_at == snapshot[:at] &&
        locked_claim.staged_blob_key == blob.key && blob.service.exist?(blob.key)

      sources = source_scope(admission, shop, actor).where(id: snapshot[:versions].keys).lock.to_a
      raise Unavailable unless sources.size == snapshot[:versions].size
      if admission.domain == "professional_customers"
        raise Unavailable unless sources.all? { it.updated_at == snapshot[:versions][it.id] }
      end
      authorize_sources!(admission, actor, sources)
      now = Time.current.round(6)
      attributes = { shop: shop, user: actor, session: Current.session,
        shop_context_version: admission.shop_context_version, membership_id: admission.membership_id,
        exports_permission_id: admission.exports_permission_id, source_count: sources.size,
        expires_at: now + 24.hours, ready_at: now, snapshot_at: snapshot[:at] }
      attributes["#{admission.domain}_permission_id"] = admission.domain_permission_id
      export_model = admission.domain == "orders" ? SellerOrderExport : SellerProfessionalCustomerExport
      export = export_model.create!(attributes)
      export.file.attach(blob)
      sources.each_slice(1_000) do |batch|
        if admission.domain == "orders"
          SellerOrderExportItem.insert_all!(batch.map {
            { shop_id: shop.id, seller_order_export_id: export.id, order_id: it.id }
          })
        else
          SellerProfessionalCustomerExportItem.insert_all!(batch.map {
            { shop_id: shop.id, seller_professional_customer_export_id: export.id,
              professional_customer_id: it.id, source_updated_at: snapshot[:versions][it.id] }
          })
        end
      end
      event_model = admission.domain == "orders" ? SellerOrderExportEvent : SellerProfessionalCustomerExportEvent
      yield if block_given?
      event_model.create!(shop: shop, actor: actor, kind: "#{admission.domain}_#{admission.format}")
      update_claim!(claim, published_at: now, published_export_id: export.id)
      # This synchronous renderer has returned; publication/journal commit and release are inseparable.
      release!(admission, claim, now)
      yield if block_given?

      export
    end
  end
  private_class_method :publish!

  def self.release!(admission, claim, at)
    released = SellerExportRenderAdmission.where(id: admission.id, shop_id: admission.shop_id,
      fencing_token: claim.fencing_token, released_at: nil).where.not(seller_export_render_slot_id: nil)
      .update_all(released_at: at, seller_export_render_slot_id: nil)
    raise Unavailable unless released == 1
  end
  private_class_method :release!

  def self.with_context(admission, isolation: :read_committed)
    Current.set(session: nil, shop_access: nil, shop_context_snapshot: nil) do
      ApplicationRecord.uncached do
        ApplicationRecord.transaction(**(isolation ? { isolation: isolation } : {})) do
          shop = Shop.find(admission.shop_id)
          actor = User.find(admission.user_id)
          session = Session.find_by(id: admission.captured_session_id, user_id: actor.id)
          expected = [ admission.captured_session_id, shop.id, admission.shop_context_version ]
          raise Unavailable unless session && [ session.id, session.selected_shop_id, session.shop_context_version ] == expected

          Current.session = session
          Current.shop_context_snapshot = expected
          ActsAsTenant.with_tenant(shop) do
            policy = admission.domain == "orders" ? SellerOrderExportPolicy : SellerProfessionalCustomerExportPolicy
            SellerExportContext.with(shop: shop, actor: actor, enabled: enabled?(admission.domain), policy: policy) do
              unless Current.session.id == admission.captured_session_id &&
                  SellerExportContext.same_permissions?(permission_context(admission), Current.shop_access, admission.domain)
                raise Unavailable
              end
              yield shop, actor
            end
          end
        end
      end
    end
  end
  private_class_method :with_context

  def self.permission_context(admission)
    Struct.new(:membership_id, :exports_permission_id, :"#{admission.domain}_permission_id").new(
      admission.membership_id, admission.exports_permission_id, admission.domain_permission_id)
  end
  private_class_method :permission_context

  def self.verify_claim!(admission, claim)
    current_admission = SellerExportRenderAdmission.lock.find_by!(id: admission.id, shop_id: admission.shop_id)
    current = SellerExportRenderClaim.lock.find_by!(id: claim.id, shop_id: admission.shop_id,
      seller_export_render_admission_id: admission.id, owner_token: claim.owner_token, fencing_token: admission.fencing_token,
      published_at: nil, published_export_id: nil, failed_at: nil)
    raise Unavailable unless current_admission.fencing_token == claim.fencing_token &&
      current_admission.released_at.nil? && current_admission.seller_export_render_slot_id

    current
  end
  private_class_method :verify_claim!

  def self.update_claim!(claim, **attributes)
    count = SellerExportRenderClaim.where(id: claim.id, owner_token: claim.owner_token,
      fencing_token: claim.fencing_token, published_at: nil, failed_at: nil).update_all(attributes)
    raise Unavailable unless count == 1
  end
  private_class_method :update_claim!

  def self.source_scope(admission, shop, actor)
    if admission.domain == "orders"
      first = admission.from_date.in_time_zone(TIME_ZONE).beginning_of_day
      last = (admission.to_date + 1.day).in_time_zone(TIME_ZONE).beginning_of_day
      SellerOrderPolicy::Scope.new(actor, Order).resolve.where(shop_id: shop.id, anonymized_at: nil, created_at: first...last)
        .includes(:shop).order(:created_at, :id)
    else
      ProfessionalCustomerPolicy::Scope.new(actor, ProfessionalCustomer).resolve.available.where(shop_id: shop.id)
        .select(:id, :shop_id, :name, :reference, :created_at, :updated_at, :archived_at).includes(:shop).order(:id)
    end
  end
  private_class_method :source_scope

  def self.authorize_sources!(admission, actor, sources)
    policy = admission.domain == "orders" ? SellerOrderPolicy : ProfessionalCustomerPolicy
    ApplicationRecord.cache do
      sources.each { raise Pundit::NotAuthorizedError unless policy.new(actor, it).show? }
    end
  end
  private_class_method :authorize_sources!

  def self.enabled?(domain)
    Rails.configuration.x.seller_export_async_admission_enabled == true &&
      Rails.configuration.x.seller_export_async_worker_enabled == true &&
      Rails.configuration.x.public_send("seller_#{domain == 'orders' ? 'order' : 'professional_customer'}_export_enabled") == true
  end
  private_class_method :enabled?

  def self.column_keys(admission)
    admission.domain == "orders" ? %w[id created_at status] : %w[id name reference created_at]
  end
  private_class_method :column_keys

  def self.locale_key(admission)
    admission.domain == "orders" ? "seller_order_export" : "seller_professional_customer_export"
  end
  private_class_method :locale_key

  def self.basename(admission)
    admission.domain == "orders" ? "commandes" : "clients-professionnels"
  end
  private_class_method :basename
end

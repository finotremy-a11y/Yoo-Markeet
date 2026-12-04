require "test_helper"
require "csv"
require "pdf/reader"

class SellerOrderExportWorkflowTest < ActiveSupport::TestCase
  setup do
    @previous_setting = Rails.configuration.x.seller_order_export_enabled
    Rails.configuration.x.seller_order_export_enabled = true
    @owner = users(:one)
    @buyer = users(:two)
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme synthétique")
    Current.session = @owner.sessions.create!
    ShopSelection.bootstrap!(user: @owner, session: Current.session)
    ActsAsTenant.with_tenant(@shop) do
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Adresse synthétique")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @order = make_order
    end
    @files = []
  end

  teardown do
    @files.each { |key| ActiveStorage::Blob.service.delete(key) }
    Rails.configuration.x.seller_order_export_enabled = @previous_setting
    Current.reset
  end

  test "CSV contains only authorized shop order identifier time and status" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      rows = CSV.parse(download(export), col_sep: ";")
      assert_equal [ "Numéro", "Date de création", "Statut" ], rows.first
      assert_equal [ @order.id.to_s, @order.created_at.in_time_zone("Europe/Paris").iso8601,
        I18n.t("orders.statuses.submitted") ], rows.last
      assert_equal 2, rows.size
      assert_equal 1, SellerOrderExportEvent.count
      assert_equal "orders_csv", SellerOrderExportEvent.sole.kind
      assert export.ready_at
      assert_equal 1, Order.count
      assert_not_includes rows.flatten.join(" "), @buyer.email_address
    end
  end

  test "PDF has the same source fields and remains bound to session and expiration" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate(format: "pdf")
      data = download(export)
      assert_equal Encoding::ASCII_8BIT, data.encoding
      assert_equal "application/pdf", export.file.blob.content_type
      assert_equal "orders_pdf", SellerOrderExportEvent.sole.kind
      text = PDF::Reader.new(StringIO.new(data)).pages.map(&:text).join("\n")
      assert_includes text, @order.id.to_s
      assert_includes text, @order.created_at.in_time_zone("Europe/Paris").iso8601
      assert_includes text, I18n.t("orders.statuses.submitted")
      assert_not_includes text, @buyer.email_address
      travel_to(export.expires_at, with_usec: true) { assert_invalid(:unavailable) { download(export) } }
      anonymize(@order)
      assert_invalid(:unavailable) { download(export) }
    end
  end

  test "unknown format refuses without a file or journal" do
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference [ "SellerOrderExport.count", "SellerOrderExportEvent.count", "ActiveStorage::Blob.count" ] do
        assert_invalid(:invalid_format) { generate(format: "html") }
      end
    end
  end

  test "PDF access revocation regrant and journal failure never leak a file" do
    staff = User.create!(email_address: "pdf-order-staff@example.com", password: "password",
      email_verified_at: Time.current)
    service = ActiveStorage::Blob.service
    original_upload = service.method(:upload)
    keys = []
    service.define_singleton_method(:upload) do |key, *arguments, **options|
      keys << key
      original_upload.call(key, *arguments, **options)
    end
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[orders exports].each { grant(membership, it) }
      Current.session = staff.sessions.create!
      ShopSelection.bootstrap!(user: staff, session: Current.session)
      %w[orders exports].each do |right|
        export = generate(actor: staff, format: "pdf")
        membership.permissions.find_by!(permission: right).destroy!
        assert_raises(Pundit::NotAuthorizedError) { download(export, actor: staff) }
        grant(membership, right)
        assert_invalid(:unavailable) { download(export, actor: staff) }
      end
      original = SellerOrderExportEvent.method(:create!)
      SellerOrderExportEvent.define_singleton_method(:create!) { |**| raise IOError, "Synthetic journal failure" }
      assert_no_difference [ "SellerOrderExport.count", "SellerOrderExportItem.count", "ActiveStorage::Blob.count" ] do
        assert_raises(IOError) { generate(actor: staff, format: "pdf") }
      end
      assert_not service.exist?(keys.last)
    ensure
      SellerOrderExportEvent.define_singleton_method(:create!, original) if original
    end
  ensure
    service.define_singleton_method(:upload, original_upload) if original_upload
  end

  test "calendar limits are inclusive and use Paris timezone including daylight saving" do
    travel_to Time.utc(2026, 3, 29, 0, 30) do
      assert_equal [ Date.new(2026, 2, 28), Date.new(2026, 3, 29) ], SellerOrderExportWorkflow.default_dates
      ActsAsTenant.with_tenant(@shop) do
        Order.where(id: @order.id).update_all(created_at: Time.utc(2026, 3, 28, 23, 0))
        assert_equal 2, CSV.parse(download(generate(from: "2026-03-29", to: "2026-03-29")), col_sep: ";").size
        assert_equal 1, CSV.parse(download(generate(from: "2026-03-28", to: "2026-03-28")), col_sep: ";").size
        assert generate(from: "2026-01-01", to: "2026-03-31")
        assert_invalid(:invalid_period) { generate(from: "2026-01-01", to: "2026-04-01") }
        assert_invalid(:invalid_period) { generate(from: "2026-02-30", to: "2026-03-01") }
        assert_invalid(:invalid_period) { generate(from: "2026-03-01", to: "2026-02-28") }
      end
    end
  end

  test "a source anonymized after creation makes its entire file unavailable" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      anonymize(@order)
      assert_invalid(:unavailable) { download(export) }
      assert_equal 1, CSV.parse(download(generate), col_sep: ";").size
    end
  end

  test "session end, context change, expiration and closed flag deny the old file" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      travel_to(export.expires_at - 1.second, with_usec: true) { assert download(export) }
      travel_to(export.expires_at, with_usec: true) { assert_invalid(:unavailable) { download(export) } }
      Rails.configuration.x.seller_order_export_enabled = false
      assert_raises(Pundit::NotAuthorizedError) { download(export) }
      Rails.configuration.x.seller_order_export_enabled = true
      ShopSelection.select!(user: @owner, session: Current.session, shop_id: @shop.id,
        version: Current.session.shop_context_version)
      assert_invalid(:unavailable) { download(export) }
      Current.session.destroy!
      Current.session = @owner.sessions.create!
      ShopSelection.bootstrap!(user: @owner, session: Current.session)
      assert_raises(ActiveRecord::RecordNotFound) { download(export) }
    end
  end

  test "a second session of the same actor cannot download the file" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      Current.session = @owner.sessions.create!
      ShopSelection.bootstrap!(user: @owner, session: Current.session)
      assert_raises(ActiveRecord::RecordNotFound) { download(export) }
    end
  end

  test "journal failure rolls back export, sources and attachment" do
    original_create = SellerOrderExportEvent.method(:create!)
    observed_keys = []
    service = ActiveStorage::Blob.service
    original_upload = service.method(:upload)
    service.define_singleton_method(:upload) do |key, *arguments, **options|
      observed_keys << key
      original_upload.call(key, *arguments, **options)
    end
    SellerOrderExportEvent.define_singleton_method(:create!) { |**| raise IOError, "Synthetic journal failure" }
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference [ "SellerOrderExport.count", "SellerOrderExportItem.count",
        "SellerOrderExportEvent.count", "ActiveStorage::Attachment.count", "ActiveStorage::Blob.count" ] do
        assert_raises(IOError) { generate }
      end
    end
    assert_equal 1, observed_keys.size
    observed_keys.each { assert_not service.exist?(it) }
  ensure
    SellerOrderExportEvent.define_singleton_method(:create!, original_create) if original_create
    service.define_singleton_method(:upload, original_upload) if original_upload
    observed_keys&.each { service.delete(it) }
  end

  test "partially failing upload removes the file and rolls back all metadata" do
    service = ActiveStorage::Blob.service
    original_upload = service.method(:upload)
    keys = []
    service.define_singleton_method(:upload) do |key, *arguments, **options|
      keys << key
      original_upload.call(key, *arguments, **options)
      raise IOError, "Synthetic storage outage"
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference [ "SellerOrderExport.count", "SellerOrderExportItem.count",
        "SellerOrderExportEvent.count", "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ] do
        assert_raises(IOError) { generate }
      end
    end
    assert_equal 1, keys.size
    keys.each { assert_not service.exist?(it) }
  ensure
    service.define_singleton_method(:upload, original_upload) if original_upload
    keys&.each { service.delete(it) }
  end

  test "enclosing transaction rollback removes the staged file and journal" do
    export = nil
    ActsAsTenant.with_tenant(@shop) do
      ApplicationRecord.transaction(requires_new: true) do
        export = generate
        assert export.file.blob.service.exist?(export.file.blob.key)
        raise ActiveRecord::Rollback
      end
      assert_not SellerOrderExport.exists?(export.id)
      assert_not ActiveStorage::Blob.service.exist?(@files.last)
      assert_equal 0, SellerOrderExportEvent.count
    end
  end

  test "an old export without readiness remains unavailable and unchanged" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      export.update_column(:ready_at, nil)
      assert_invalid(:unavailable) { download(export) }
      assert_nil export.reload.ready_at
      assert export.file.attached?
    end
  end

  test "missing file is reported and rejected" do
    reporter = Rails.error
    original_report = reporter.method(:report)
    reported = nil
    reporter.define_singleton_method(:report) { |error, **options| reported = [ error, options ] }
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      export.file.blob.delete
      assert_invalid(:unavailable) { download(export) }
    end
    assert_instance_of ActiveStorage::FileNotFoundError, reported.first
    assert_equal({ handled: true, context: { export_domain: "orders" } }, reported.last)
  ensure
    reporter.define_singleton_method(:report, original_report) if original_report
  end

  test "both staff permissions are required and regranting a withdrawn permission never restores a file" do
    staff = User.create!(email_address: "synthetic-export-staff@example.com", password: "password",
      email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      grant(membership, "exports")
      Current.session = staff.sessions.create!
      ShopSelection.bootstrap!(user: staff, session: Current.session)
      assert_raises(Pundit::NotAuthorizedError) { generate(actor: staff) }
      grant(membership, "orders")
      export = generate(actor: staff)
      assert download(export, actor: staff)
      membership.permissions.find_by!(permission: "orders").destroy!
      assert_raises(Pundit::NotAuthorizedError) { download(export, actor: staff) }
      grant(membership, "orders")
      assert_invalid(:unavailable) { download(export, actor: staff) }
    end
  end

  test "exactly 5000 orders are exported but 5001 refuses the entire file" do
    ActsAsTenant.with_tenant(@shop) do
      now = Time.current
      rows = Array.new(4_999) do |index|
        { shop_id: @shop.id, user_id: @buyer.id, fulfillment_slot_id: @slot.id,
          submission_key: "synthetic-#{index}", summary_digest: "synthetic", summary: { "synthetic" => true },
          subtotal_cents: 0, fee_cents: 0, total_cents: 0, created_at: now, updated_at: now }
      end
      rows.each_slice(1_000) { |batch| Order.insert_all!(batch) }
      export = generate
      assert_equal 5_000, export.source_count
      assert_equal 5_001, CSV.parse(download(export), col_sep: ";").size
      pdf = generate(format: "pdf")
      assert_equal 5_000, pdf.source_count
      reader = PDF::Reader.new(StringIO.new(download(pdf)))
      texts = reader.pages.map(&:text)
      assert_equal 5_000, texts.sum { |text| text.scan(/^[ \t]*Numéro[ \t]*:/).size }
      ids = texts.flat_map { |text| text.scan(/^[ \t]*Numéro[ \t]*:[ \t]*(\d+)[ \t]*$/).flatten.map(&:to_i) }
      assert_equal 5_000, ids.size
      assert_equal ids.size, ids.uniq.size
      assert_equal Order.order(:id).pluck(:id), ids.sort
      make_order
      assert_no_difference [ "SellerOrderExport.count", "SellerOrderExportEvent.count" ] do
        assert_invalid(:too_many) { generate }
        assert_invalid(:too_many) { generate(format: "pdf") }
      end
    end
  end

  test "order scope and source tenant never include another shop" do
    other_owner = User.create!(email_address: "synthetic-export-other@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme")
    other_order = ActsAsTenant.with_tenant(other_shop) do
      point = FulfillmentPoint.create!(name: "Autre", mode: "pickup", location: "Adresse fictive")
      slot = point.fulfillment_slots.create!(shop: other_shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      Order.create!(user: @buyer, fulfillment_slot: slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "private" => "autre" }, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
    end
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      assert_equal [ @order.id ], export.items.pluck(:order_id)
      assert_not_includes CSV.parse(download(export), col_sep: ";").drop(1).map(&:first), other_order.id.to_s
    end
  end

  private
    def make_order
      Order.create!(user: @buyer, fulfillment_slot: @slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "private" => "donnee confidentielle fictive" },
        subtotal_cents: 500, fee_cents: 0, total_cents: 500)
    end

    def anonymize(order)
      Order.where(id: order.id).update_all(user_id: nil, fulfillment_slot_id: nil, submission_key: nil,
        summary_digest: nil, anonymized_at: Time.current)
    end

    def grant(membership, key)
      membership.permissions.create!(permission: key, granted_by: @owner, granted_at: Time.current)
    end

    def generate(from: nil, to: nil, actor: @owner, format: "csv")
      first, last = SellerOrderExportWorkflow.default_dates
      result = SellerOrderExportWorkflow.create!(shop: @shop, actor: actor, from: from || first.iso8601,
        to: to || last.iso8601, format: format)
      @files << result.file.blob.key
      result
    end

    def download(export, actor: @owner)
      SellerOrderExportWorkflow.download!(id: export.id, shop: @shop, actor: actor)
    end

    def assert_invalid(code, &block)
      error = assert_raises(SellerOrderExportWorkflow::Invalid, &block)
      assert_equal code, error.code
    end
end

require "test_helper"
require "csv"
require "pdf/reader"

class SellerProfessionalCustomerExportWorkflowTest < ActiveSupport::TestCase
  setup do
    @previous_setting = Rails.configuration.x.seller_professional_customer_export_enabled
    Rails.configuration.x.seller_professional_customer_export_enabled = true
    @owner = users(:one)
    @owner.update!(seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme synthétique")
    Current.session = @owner.sessions.create!
    ShopSelection.bootstrap!(user: @owner, session: Current.session)
    @customer = ActsAsTenant.with_tenant(@shop) do
      ProfessionalCustomer.create!(name: "Cantine synthétique", reference: "00123",
        commercial_terms: "Conditions confidentielles", payment_terms: "Paiement confidentiel", instructions: "Instruction confidentielle")
    end
    @keys = []
  end

  teardown do
    @keys.each { |key| ActiveStorage::Blob.service.delete(key) }
    Rails.configuration.x.seller_professional_customer_export_enabled = @previous_setting
    Current.reset
  end

  test "exact four columns include old active customers but never confidential fields or archived customers" do
    ActsAsTenant.with_tenant(@shop) do
      @customer.update_columns(created_at: 4.years.ago)
      ProfessionalCustomer.create!(name: "Archive exclue", archived_at: Time.current)
      export = generate
      rows = CSV.parse(download(export), col_sep: ";")
      assert_equal [ "Identifiant", "Nom professionnel", "Référence", "Date de création" ], rows.first
      assert_equal [ @customer.id.to_s, "'Cantine synthétique", "'00123",
        @customer.created_at.in_time_zone("Europe/Paris").iso8601 ], rows.last
      assert_equal 2, rows.size
      assert_equal "professional_customers_csv", SellerProfessionalCustomerExportEvent.sole.kind
      assert export.ready_at
      assert_equal 1, export.items.count
      %w[Conditions Paiement Instruction Archive].each { assert_not_includes download(export), it }
    end
  end

  test "text cells are safe for formulas whitespace quotes separators newlines and leading zeroes" do
    values = [ "=1+1", "+SUM(1)", "-1", "@SUM(1)", "\t=1", "\r=1", "  =1", "'=1", "00001",
      "Texte;\"cité\"\nSuite" ]
    ActsAsTenant.with_tenant(@shop) do
      @customer.update!(reference: nil)
      values.each { ProfessionalCustomer.create!(name: it, reference: it) }
      rows = CSV.parse(download(generate), col_sep: ";").drop(1)
      assert_equal "", rows.first[2]
      values.zip(rows.drop(1)).each do |value, row|
        assert_equal "'#{value}", row[1]
        assert_equal "'#{value}", row[2]
        assert_equal 4, row.size
      end
    end
  end

  test "PDF preserves accents references and long unbroken fields across pages without CSV prefixes" do
    ActsAsTenant.with_tenant(@shop) do
      @customer.update!(name: "Épicerie été", reference: "=000123")
      24.times { |index| ProfessionalCustomer.create!(name: "Très longue fiche #{index}", reference: "Réf#{index}") }
      export = generate(format: "pdf")
      assert_equal "application/pdf", export.file.blob.content_type
      assert_equal "professional_customers_pdf", SellerProfessionalCustomerExportEvent.sole.kind
      data = download(export)
      assert_equal Encoding::ASCII_8BIT, data.encoding
      reader = PDF::Reader.new(StringIO.new(data))
      assert_operator reader.page_count, :>, 1
      text = reader.pages.map(&:text).join("\n")
      assert_includes text, "Épicerie été"
      assert_includes text, "=000123"
      assert_not_includes text, "'=000123"
      assert_not_includes text, "Instruction confidentielle"
      travel_to(export.expires_at, with_usec: true) { assert_invalid(:unavailable) { download(export) } }
      @customer.update!(reference: "modifiée")
      assert_invalid(:unavailable) { download(export) }
    end
  end

  test "unsupported PDF characters and invalid format fail without recording or uploading" do
    ActsAsTenant.with_tenant(@shop) do
      @customer.update!(reference: "référence 🚜")
      assert_no_difference [ "SellerProfessionalCustomerExport.count", "SellerProfessionalCustomerExportEvent.count",
        "ActiveStorage::Blob.count" ] do
        assert_invalid(:unsupported_character) { generate(format: "pdf") }
        assert_invalid(:invalid_format) { generate(format: "html") }
      end
      assert_includes download(generate), "🚜"
    end
  end

  test "PDF revocations and journal rollback retain the existing protection" do
    staff = User.create!(email_address: "pdf-customer-staff@example.com", password: "password",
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
      %w[professional_customers exports].each { grant(membership, it) }
      Current.session = staff.sessions.create!
      ShopSelection.bootstrap!(user: staff, session: Current.session)
      %w[professional_customers exports].each do |right|
        export = generate(actor: staff, format: "pdf")
        membership.permissions.find_by!(permission: right).destroy!
        assert_raises(Pundit::NotAuthorizedError) { download(export, actor: staff) }
        grant(membership, right)
        assert_invalid(:unavailable) { download(export, actor: staff) }
      end
      original = SellerProfessionalCustomerExportEvent.method(:create!)
      SellerProfessionalCustomerExportEvent.define_singleton_method(:create!) { |**| raise IOError, "Synthetic journal failure" }
      assert_no_difference [ "SellerProfessionalCustomerExport.count", "SellerProfessionalCustomerExportItem.count",
        "ActiveStorage::Blob.count" ] do
        assert_raises(IOError) { generate(actor: staff, format: "pdf") }
      end
      assert_not service.exist?(keys.last)
    ensure
      SellerProfessionalCustomerExportEvent.define_singleton_method(:create!, original) if original
    end
  ensure
    service.define_singleton_method(:upload, original_upload) if original_upload
  end

  test "source edits and archiving invalidate the complete snapshot" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      @customer.update!(name: "Nom corrigé")
      assert_invalid(:unavailable) { download(export) }
      @customer.update!(name: "Cantine synthétique")
      assert_invalid(:unavailable) { download(export) }
      current = generate
      @customer.update!(archived_at: Time.current)
      assert_invalid(:unavailable) { download(current) }
      assert_equal 1, CSV.parse(download(generate), col_sep: ";").size
    end
  end

  test "deleting a source removes its reference and refuses the entire snapshot" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      ProfessionalCustomerEvent.where(professional_customer_id: @customer.id).delete_all
      @customer.delete
      assert_equal 0, export.items.count
      assert_invalid(:unavailable) { download(export) }
    end
  end

  test "an enclosing transaction rollback deletes its staged file" do
    export = nil
    ActsAsTenant.with_tenant(@shop) do
      ApplicationRecord.transaction(requires_new: true) do
        export = generate
        assert export.file.blob.service.exist?(export.file.blob.key)
        raise ActiveRecord::Rollback
      end
      assert_not SellerProfessionalCustomerExport.exists?(export.id)
      assert_not ActiveStorage::Blob.service.exist?(@keys.last)
      assert_equal 0, SellerProfessionalCustomerExportEvent.count
    end
  end

  test "deadline second session selection and closed flag deny the file" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      travel_to(export.expires_at - 1.second, with_usec: true) { assert download(export) }
      travel_to(export.expires_at, with_usec: true) { assert_invalid(:unavailable) { download(export) } }
      Rails.configuration.x.seller_professional_customer_export_enabled = false
      assert_raises(Pundit::NotAuthorizedError) { download(export) }
      Rails.configuration.x.seller_professional_customer_export_enabled = true
      old_session = Current.session
      Current.session = @owner.sessions.create!
      ShopSelection.bootstrap!(user: @owner, session: Current.session)
      assert_raises(ActiveRecord::RecordNotFound) { download(export) }
      Current.session = old_session
      ShopSelection.select!(user: @owner, session: old_session, shop_id: @shop.id, version: old_session.shop_context_version)
      assert_invalid(:unavailable) { download(export) }
      old_session.destroy!
      assert_raises(Pundit::NotAuthorizedError) { download(export) }
    end
  end

  test "each staff right is required and regranting either cannot revive its file" do
    staff = User.create!(email_address: "synthetic-pro-export@example.com", password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      grant(membership, "exports")
      Current.session = staff.sessions.create!
      ShopSelection.bootstrap!(user: staff, session: Current.session)
      assert_raises(Pundit::NotAuthorizedError) { generate(actor: staff) }
      grant(membership, "professional_customers")
      %w[professional_customers exports].each do |right|
        export = generate(actor: staff)
        assert download(export, actor: staff)
        membership.permissions.find_by!(permission: right).destroy!
        assert_raises(Pundit::NotAuthorizedError) { download(export, actor: staff) }
        grant(membership, right)
        assert_invalid(:unavailable) { download(export, actor: staff) }
      end
    end
  end

  test "individual customer policy is checked during generation and download" do
    original = ProfessionalCustomerPolicy.instance_method(:show?)
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      ProfessionalCustomerPolicy.define_method(:show?) { record.persisted? ? false : original.bind_call(self) }
      assert_raises(Pundit::NotAuthorizedError) { download(export) }
      assert_no_difference [ "SellerProfessionalCustomerExport.count", "SellerProfessionalCustomerExportEvent.count" ] do
        assert_raises(Pundit::NotAuthorizedError) { generate }
      end
    end
  ensure
    ProfessionalCustomerPolicy.define_method(:show?, original) if original
  end

  test "5000 customers succeed and 5001 refuses all metadata" do
    ActsAsTenant.with_tenant(@shop) do
      rows = Array.new(4_999) { |index| { shop_id: @shop.id, name: "Synthétique #{index}" } }
      rows.each_slice(1_000) { ProfessionalCustomer.insert_all!(it) }
      export = generate
      assert_equal 5_000, export.source_count
      assert_equal 5_001, CSV.parse(download(export), col_sep: ";").size
      pdf = generate(format: "pdf")
      assert_equal 5_000, pdf.source_count
      reader = PDF::Reader.new(StringIO.new(download(pdf)))
      texts = reader.pages.map(&:text)
      assert_equal 5_000, texts.sum { |text| text.scan(/^[ \t]*Identifiant[ \t]*:/).size }
      ids = texts.flat_map { |text| text.scan(/^[ \t]*Identifiant[ \t]*:[ \t]*(\d+)[ \t]*$/).flatten.map(&:to_i) }
      assert_equal 5_000, ids.size
      assert_equal ids.size, ids.uniq.size
      assert_equal ProfessionalCustomer.order(:id).pluck(:id), ids.sort
      ProfessionalCustomer.create!(name: "Une fiche de trop")
      assert_no_difference [ "SellerProfessionalCustomerExport.count", "SellerProfessionalCustomerExportEvent.count" ] do
        assert_invalid(:too_many) { generate }
        assert_invalid(:too_many) { generate(format: "pdf") }
      end
    end
  end

  test "another tenant source is excluded and closed shop or suspended owner is refused" do
    other_owner = users(:two)
    other_owner.update!(seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme")
    ActsAsTenant.with_tenant(other_shop) { ProfessionalCustomer.create!(name: "Autre client secret") }
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      assert_equal [ @customer.id ], export.items.pluck(:professional_customer_id)
      assert_not_includes download(export), "Autre client secret"
      assert_raises(Pundit::NotAuthorizedError) do
        SellerProfessionalCustomerExportWorkflow.download!(id: export.id, shop: other_shop, actor: @owner)
      end
      @shop.update!(closed_at: Time.current)
      assert_raises(Pundit::NotAuthorizedError) { download(export) }
      @shop.update!(closed_at: nil)
      @owner.update!(moderation_suspended_at: Time.current)
      assert_raises(Pundit::NotAuthorizedError) { download(export) }
    end
  end

  test "journal failure rolls back metadata and deletes the uploaded file" do
    original = SellerProfessionalCustomerExportEvent.method(:create!)
    observed_keys = []
    service = ActiveStorage::Blob.service
    original_upload = service.method(:upload)
    service.define_singleton_method(:upload) do |key, *arguments, **options|
      observed_keys << key
      original_upload.call(key, *arguments, **options)
    end
    SellerProfessionalCustomerExportEvent.define_singleton_method(:create!) { |**| raise IOError, "Synthetic journal failure" }
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference [ "SellerProfessionalCustomerExport.count", "SellerProfessionalCustomerExportItem.count",
        "SellerProfessionalCustomerExportEvent.count", "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ] do
        assert_raises(IOError) { generate }
      end
    end
    assert_equal 1, observed_keys.size
    observed_keys.each { assert_not service.exist?(it) }
  ensure
    SellerProfessionalCustomerExportEvent.define_singleton_method(:create!, original) if original
    service.define_singleton_method(:upload, original_upload) if original_upload
    observed_keys&.each { service.delete(it) }
  end

  test "partially failing storage rolls back and never marks an export ready" do
    service = ActiveStorage::Blob.service
    original = service.method(:upload)
    keys = []
    service.define_singleton_method(:upload) do |key, *arguments, **options|
      keys << key
      original.call(key, *arguments, **options)
      raise IOError, "Synthetic storage outage"
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_no_difference [ "SellerProfessionalCustomerExport.count", "SellerProfessionalCustomerExportEvent.count",
        "ActiveStorage::Blob.count", "ActiveStorage::Attachment.count" ] do
        assert_raises(IOError) { generate }
      end
    end
    assert_equal 1, keys.size
    keys.each { assert_not service.exist?(it) }
  ensure
    service.define_singleton_method(:upload, original) if original
    keys&.each { service.delete(it) }
  end

  test "missing file is reported and rejected instead of returning successful bytes" do
    ActsAsTenant.with_tenant(@shop) do
      export = generate
      export.file.blob.delete
      assert_invalid(:unavailable) { download(export) }
    end
  end

  private
    def generate(actor: @owner, format: "csv")
      export = SellerProfessionalCustomerExportWorkflow.create!(shop: @shop, actor: actor, format: format)
      @keys << export.file.blob.key
      export
    end

    def download(export, actor: @owner)
      SellerProfessionalCustomerExportWorkflow.download!(id: export.id, shop: @shop, actor: actor)
    end

    def grant(membership, key)
      membership.permissions.create!(permission: key, granted_by: @owner, granted_at: Time.current)
    end

    def assert_invalid(code, &block)
      error = assert_raises(SellerProfessionalCustomerExportWorkflow::Invalid, &block)
      assert_equal code, error.code
    end
end

require "test_helper"
require "test_helpers/professional_scenario_helper"
require "test_helpers/billing_legal_test_helper"
require "pdf/reader"
require "timeout"

class Seller::BillingOriginalInvoiceTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def before_setup
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    super
  end

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  setup do
    @previous_billing = Rails.configuration.x.billing_enabled
    @previous_issuance_flag = ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"]
    @previous_renderer_flag = ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"]
    Rails.configuration.x.billing_enabled = true
    ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] = "1"
    ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = "1"
    @seed_seller = User.create!(email_address: "invoice-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "invoice-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    @draft, @version, @note, @issuer = ActsAsTenant.with_tenant(@shop) do
      @product.update!(tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0)
      order = submit_professional_order
      deliver_professional_order(order)
      note = order.reload.delivery_note
      Current.session = @seller_session
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ note.id ], key: SecureRandom.uuid)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      [ draft, version, note, issuer ]
    end
    @input = { version_id: @version.id, request_key: SecureRandom.uuid,
      legal_details: synthetic_billing_details(customer: @customer, notes: [ @note ]) }
    sign_in_as(@seller)
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing
    ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] = @previous_issuance_flag
    ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] = @previous_renderer_flag
    Current.reset
  end

  test "seller issues and reads marked archived bytes without regenerating or renumbering" do
    before = state
    post_invoice
    assert_response :success
    invoice_id = response.parsed_body.fetch("id")
    assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    file = ActsAsTenant.with_tenant(@shop) do
      BillingDocumentFile.find_by!(billing_document_id: invoice_id, kind: "definitive_original_pdf")
    end

    get invoice_draft_path(@draft)
    assert_response :success
    assert_includes response.body, I18n.t("invoicing.test_original_invoice")
    get seller_billing_invoice_path(invoice_id)
    assert_response :success
    assert_equal file.verified_bytes!, response.body
    assert_includes response.headers["Content-Disposition"], "facture-TEST-"
    assert_includes response.headers["Cache-Control"], "no-store"
    pages = PDF::Reader.new(StringIO.new(response.body)).pages
    assert_not_empty pages
    pages.each { |page| assert_includes page.text, "ÉPREUVE DE RENDU — TEST — NON VALABLE" }

    with_override(BillingDocumentPdf, :render_test_definitive_candidate, ->(**) { raise "unexpected regeneration" }) do
      post_invoice
      assert_response :success
      assert_equal invoice_id, response.parsed_body.fetch("id")
    end
    assert_equal before.zip([ 1, 1, 1 ]).map(&:sum), state
    assert_equal file.content, file.reload.verified_bytes!
  end

  test "render failure rolls back document archive and shared issuer number" do
    before = state
    with_override(BillingDocumentPdf, :render_test_definitive_candidate,
      ->(**) { raise BillingDocumentPdf::MissingData.new([ :synthetic_test ]) }) { post_invoice }
    assert_response :service_unavailable
    assert_equal before, state
  end

  test "an incorrectly marked rendered file rolls back document archive and number" do
    before = state
    result = BillingDocumentPdf::Result.new(pdf: marked_test_pdf, warnings: [])
    with_override(BillingDocumentPdf, :render_test_definitive_candidate, ->(**) { result }) { post_invoice }
    assert_response :service_unavailable
    assert_equal before, state
  end

  test "authorization and tenant scope are enforced for original consultation" do
    invoice_id = issue_invoice
    outsider = User.create!(email_address: "invoice-outsider-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: outsider, status: "accepted")
    Shop.create!(user: outsider, seller_application: application, name: "Other synthetic farm")
    sign_in_as(outsider)
    get seller_billing_invoice_path(invoice_id)
    assert_response :not_found

    staff = User.create!(email_address: "invoice-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        member.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      member
    end
    sign_in_as(staff)
    get seller_billing_invoice_path(invoice_id)
    assert_response :success
    ActsAsTenant.with_tenant(@shop) { membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller) }
    get seller_billing_invoice_path(invoice_id)
    assert_not_equal 200, response.status
    assert_not_includes response.body, "Synthetic issuer"
  end

  test "original waiting on shop lock is denied after staff revocation" do
    invoice_id = issue_invoice
    staff = User.create!(email_address: "invoice-race-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        member.permissions.create!(permission:, granted_by: @seller, granted_at: Time.current)
      end
      member
    end
    file = ActsAsTenant.with_tenant(@shop) do
      BillingDocumentFile.find_by!(billing_document_id: invoice_id, kind: "definitive_original_pdf")
    end
    bytes = file.verified_bytes!
    file_attributes = file.attributes
    invoice_attributes = ActsAsTenant.with_tenant(@shop) { BillingDocument.find(invoice_id).attributes }
    before = state
    owner_session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    reader = ActionDispatch::Integration::Session.new(Rails.application)
    cookie = ActionDispatch::TestRequest.create.cookie_jar
    cookie.signed[:session_id] = staff.sessions.create!.id
    reader.cookies["session_id"] = cookie[:session_id]
    reader.get seller_billing_invoice_path(invoice_id)
    assert_equal 200, reader.response.status
    assert_equal bytes, reader.response.body
    assert_includes ActiveRecord::MigrationContext.ancestors, B2bMigrationRefusal
    assert_includes ActiveRecord::Migrator.ancestors, B2bMigrationRefusal
    assert_includes ActiveRecord::Migration.ancestors, B2bDirectMigrationRefusal

    started = Queue.new
    loaded = Queue.new
    result = Queue.new
    worker = nil
    ActsAsTenant.with_tenant(@shop) do
      ApplicationRecord.transaction do
        Current.session = owner_session
        ShopStaffWorkflow.new(actor: @seller, shop: @shop).revoke!(membership.id)
        blocker_pid = Integer(ApplicationRecord.connection.select_value("SELECT pg_backend_pid()"))
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do |connection|
            connection.execute("SET statement_timeout = '10s'")
            subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
              sql = payload[:sql].to_s
              loaded << true if Thread.current[:observe_original] && sql.match?(/\ASELECT "billing_documents"\.\* FROM "billing_documents"/i)
            end
            begin
              Thread.current[:observe_original] = true
              started << Integer(connection.select_value("SELECT pg_backend_pid()"))
              reader.get seller_billing_invoice_path(invoice_id)
              result << [ reader.response.status, reader.response.body ]
            rescue StandardError => error
              result << error
            ensure
              ActiveSupport::Notifications.unsubscribe(subscriber)
              Current.reset
              ActsAsTenant.current_tenant = nil
              connection.execute("RESET statement_timeout")
            end
          end
        end
        waiter_pid = Timeout.timeout(10) { started.pop }
        row = Timeout.timeout(10) do
          loop do
            activity = ApplicationRecord.connection.uncached do
              ApplicationRecord.connection.execute("SELECT pg_stat_clear_snapshot()")
              ApplicationRecord.connection.select_one(<<~SQL)
                SELECT wait_event_type, query FROM pg_stat_activity
                WHERE pid = #{waiter_pid} AND wait_event_type = 'Lock'
                  AND #{blocker_pid} = ANY(pg_blocking_pids(pid))
              SQL
            end
            break activity if activity
            Thread.pass
          end
        end
        assert_equal "Lock", row.fetch("wait_event_type")
        assert_match(/"shops".*FOR SHARE/im, row.fetch("query"))
        assert_equal true, loaded.pop(true)
        assert_raises(ThreadError) { result.pop(true) }
      end
    end

    outcome = Timeout.timeout(15) { result.pop }
    raise outcome if outcome.is_a?(StandardError)

    status, body = outcome
    assert_equal 404, status
    assert_not_includes body, bytes
    assert_not_includes body, "Synthetic issuer"
    assert_equal before, state
    ActsAsTenant.with_tenant(@shop) do
      assert_equal invoice_attributes, BillingDocument.find(invoice_id).attributes
      assert_equal file_attributes, file.reload.attributes
      assert_equal bytes, file.verified_bytes!
    end
    get seller_billing_invoice_path(invoice_id)
    assert_response :success
    assert_equal bytes, response.body
  ensure
    raise "Concurrent request did not finish" if worker && !worker.join(15)

    Current.reset
  end

  test "missing guard refuses issue and consultation without changing state" do
    invoice_id = issue_invoice
    before = state
    %w[BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST BILLING_DEFINITIVE_ORIGINAL_TEST BILLING_ISOLATED_TEST].each do |flag|
      original = ENV[flag]
      ENV[flag] = "0"
      post_invoice
      assert_response :not_found
      get seller_billing_invoice_path(invoice_id)
      assert_response :not_found
      ENV[flag] = original
    end
    with_override(BillingIsolatedSchemaGuard, :verify!, -> { raise BillingIsolatedSchemaGuard::Unavailable }) do
      post_invoice
      assert_response :not_found
      get seller_billing_invoice_path(invoice_id)
      assert_response :not_found
      get invoice_draft_path(@draft)
      assert_response :success
      assert_not_includes response.body, I18n.t("invoicing.test_original_invoice")
    end
    with_override(Rails, :env, -> { ActiveSupport::StringInquirer.new("production") }) do
      assert_raises(BillingOriginalIssuanceWorkflow::Unavailable) { BillingOriginalIssuanceWorkflow.require_enabled! }
    end
    assert_equal before, state
  end

  %w[synthetic_original_pdf original_pdf].each do |kind|
    test "#{kind} archive is never promoted or downloaded" do
      document = build_unarchived_invoice
      bytes = marked_test_pdf
      ActsAsTenant.with_tenant(@shop) do
        BillingDocumentFile.create!(shop: @shop, billing_document: document, kind: kind, media_type: "application/pdf",
          content: bytes, byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
      end
      get seller_billing_invoice_path(document.id)
      assert_response :service_unavailable
      assert_not_equal bytes, response.body
      post_invoice
      assert_response :service_unavailable
    end
  end

  test "corrupted malformed or incorrectly marked archives are not served" do
    invoice_id = issue_invoice
    original_find = BillingDocumentFile.method(:find_by)
    with_override(BillingDocumentFile, :find_by, lambda { |*args, **kwargs|
      file = original_find.call(*args, **kwargs)
      file.define_singleton_method(:verified_bytes!) { raise BillingDocumentFileArchive::IntegrityError } if file
      file
    }) do
      get seller_billing_invoice_path(invoice_id)
      assert_response :service_unavailable
    end
    with_override(BillingDocumentFile, :find_by, lambda { |*args, **kwargs|
      file = original_find.call(*args, **kwargs)
      file.define_singleton_method(:verified_bytes!) { "%PDF-1.0\nTEST ONLY\n" } if file
      file
    }) do
      get seller_billing_invoice_path(invoice_id)
      assert_response :service_unavailable
    end
    valid_test_pdf = marked_test_pdf
    assert_includes PDF::Reader.new(StringIO.new(valid_test_pdf)).pages.first.text, "TEST"
    with_override(BillingDocumentFile, :find_by, lambda { |*args, **kwargs|
      file = original_find.call(*args, **kwargs)
      file.define_singleton_method(:verified_bytes!) { valid_test_pdf } if file
      file
    }) do
      get seller_billing_invoice_path(invoice_id)
      assert_response :service_unavailable
      assert_not_equal valid_test_pdf, response.body
      post_invoice
      assert_response :service_unavailable
    end
    mixed_pages = Prawn::Document.new do
      font Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s
      text I18n.t("billing_pdf.definitive_test_candidate")
      start_new_page
      text "TEST - NOT VALID"
    end.render
    pages = PDF::Reader.new(StringIO.new(mixed_pages)).pages
    assert_includes pages.first.text, I18n.t("billing_pdf.definitive_test_candidate")
    assert_includes pages.last.text, "TEST"
    with_override(BillingDocumentFile, :find_by, lambda { |*args, **kwargs|
      file = original_find.call(*args, **kwargs)
      file.define_singleton_method(:verified_bytes!) { mixed_pages } if file
      file
    }) do
      get seller_billing_invoice_path(invoice_id)
      assert_response :service_unavailable
      assert_not_equal mixed_pages, response.body
    end
  end

  private
    def marked_test_pdf
      Prawn::Document.new { text "TEST - NOT VALID" }.render
    end

    def post_invoice
      post seller_invoice_draft_billing_invoices_path(@draft), params: { billing_invoice: @input }, as: :json
    end

    def issue_invoice
      post_invoice
      assert_response :success
      response.parsed_body.fetch("id")
    end

    def state
      ActsAsTenant.with_tenant(@shop) { [ BillingDocument.count, BillingDocumentFile.count, @issuer.reload.next_number ] }
    end

    def build_unarchived_invoice
      Current.session = @seller_session
      ActsAsTenant.with_tenant(@shop) do
        BillingWorkflow.send(:issue_document!, actor: @seller, draft_id: @draft.id, version_id: @version.id,
          request_key: @input.fetch(:request_key), legal_details: @input.fetch(:legal_details))
      end
    end

    def with_override(target, name, replacement)
      original = target.method(name)
      target.define_singleton_method(name, replacement)
      yield
    ensure
      target.define_singleton_method(name, original) if original
    end
end

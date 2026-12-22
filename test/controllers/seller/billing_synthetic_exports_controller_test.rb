require "test_helper"
require "test_helpers/professional_scenario_helper"
require "test_helpers/billing_legal_test_helper"

class Seller::BillingSyntheticExportsControllerTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def users(name)
    { one: @seller_seed, two: @buyer_seed }.fetch(name)
  end

  setup do
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    @previous_billing = Rails.configuration.x.billing_enabled
    @previous_fiscal_confirmation = Rails.configuration.x.fiscal_confirmation_enabled
    @previous_flag = ENV[SellerBillingSyntheticExport::FLAG]
    Rails.configuration.x.billing_enabled = true
    Rails.configuration.x.fiscal_confirmation_enabled = true
    ENV[SellerBillingSyntheticExport::FLAG] = "1"
    @seller_seed = User.create!(email_address: "export-seller-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @buyer_seed = User.create!(email_address: "export-buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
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
      @issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
        legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: @issuer)
      @invoice = BillingWorkflow.send(:issue_document!, actor: @seller, draft_id: draft.id, version_id: version.id,
        request_key: SecureRandom.uuid, legal_details: synthetic_billing_details(customer: @customer, notes: [ note ]))
    end
    sign_in_as(@seller)
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing unless @previous_billing.nil?
    Rails.configuration.x.fiscal_confirmation_enabled = @previous_fiscal_confirmation unless @previous_fiscal_confirmation.nil?
    ENV[SellerBillingSyntheticExport::FLAG] = @previous_flag
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "immediate export is synthetic private and leaves billing unchanged" do
    before = billing_state
    files_before = temporary_files
    mode = nil
    original = Tempfile.method(:create)
    with_override(Tempfile, :create, ->(*args, &block) {
      original.call(*args) do |file|
        mode = File.stat(file.path).mode & 0o777
        block.call(file)
      end
    }) { export }

    assert_response :success
    assert_equal 0o600, mode
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_includes response.headers["Content-Disposition"], "export-synthetique-TEST.json"
    payload = JSON.parse(response.body)
    assert_equal true, payload.fetch("test_only")
    assert_equal true, payload.fetch("not_accounting_format")
    document = payload.fetch("documents").sole
    assert_equal @invoice.id, document.fetch("id")
    assert_equal @invoice.amount_cents, document.fetch("stored_amount_cents")
    assert_equal @invoice.fiscal_snapshot.fetch("totals").slice("base_cents", "tax_cents", "total_cents"),
      document.fetch("totals").except("rates")
    assert_equal @invoice.fiscal_snapshot.dig("totals", "rates").size, document.dig("totals", "rates").size
    assert_not_includes response.body, "payment"
    assert_not_includes response.body, "Synthetic issuer"
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "another shop cannot receive a document" do
    other = User.create!(email_address: "export-other-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    sign_in_as(other)

    export
    assert_response :success
    assert_empty JSON.parse(response.body).fetch("documents")
    assert_not_includes response.body, @invoice.id.to_s
  end

  test "staff needs export invoice and delivery rights and loses access on revocation" do
    staff = User.create!(email_address: "export-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[exports professional_customers invoice_drafts].each do |permission|
        member.permissions.create!(permission:, granted_by: @seller, granted_at: Time.current)
      end
      member
    end
    sign_in_as(staff)
    export
    assert_response :forbidden

    ActsAsTenant.with_tenant(@shop) do
      membership.permissions.create!(permission: "deliveries", granted_by: @seller, granted_at: Time.current)
    end
    export
    assert_response :success
    assert_equal [ @invoice.id ], JSON.parse(response.body).fetch("documents").pluck("id")

    ActsAsTenant.with_tenant(@shop) { membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller) }
    export
    assert_not_equal 200, response.status
    assert_not_includes response.body, @invoice.number.to_s
  end

  test "disabled guard refuses without reading documents" do
    ENV[SellerBillingSyntheticExport::FLAG] = "0"
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_raises(SellerBillingSyntheticExport::Unavailable) do
        SellerBillingSyntheticExport.generate!(shop: @shop, actor: @seller, from: date, to: date)
      end
    end
    assert_empty statements
    export
    assert_response :not_found

    ENV[SellerBillingSyntheticExport::FLAG] = "1"
    with_override(Rails, :env, -> { ActiveSupport::StringInquirer.new("production") }) do
      assert_raises(SellerBillingSyntheticExport::Unavailable) do
        SellerBillingSyntheticExport.generate!(shop: @shop, actor: @seller, from: date, to: date)
      end
    end
  end

  test "invalid period and incomplete or inconsistent snapshots fail closed" do
    before = billing_state
    files_before = temporary_files
    post seller_billing_synthetic_export_path, params: { from: "invalid", to: date }
    assert_response :unprocessable_entity

    incomplete = @invoice.dup
    incomplete.legal_snapshot = nil
    assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, incomplete) }
    inconsistent = @invoice.dup
    inconsistent.fiscal_snapshot = @invoice.fiscal_snapshot.deep_dup
    inconsistent.fiscal_snapshot.fetch("totals")["tax_cents"] += 1
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, inconsistent) }
    end
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "rejects unavailable draft versions and inconsistent delivery dates" do
    before = billing_state
    files_before = temporary_files
    ActsAsTenant.with_tenant(@shop) do
      missing_version = copy_with_source(@invoice) { }
      missing_version.association(:invoice_draft_version).target = nil
      missing_version.association(:invoice_draft_version).loaded!
      error = assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, missing_version)
      end
      assert_equal "Préparation indisponible", error.message

      mismatched_date = copy_with_source(@invoice) do |snapshot|
        snapshot.fetch("deliveries").sole["delivered_at"] = "2000-01-01T00:00:00.000000Z"
      end
      error = assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, mismatched_date)
      end
      assert_equal "Livraisons incohérentes", error.message
    end
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "rejects invoice line and fee identifiers inconsistent with fiscal sources" do
    invoice = issue_synthetic_invoice(price: 100, basis: "ht", fee: 20)
    before = billing_state
    files_before = temporary_files
    ActsAsTenant.with_tenant(@shop) do
      sample = copy_with_source(invoice) { }
      line = invoice.billing_invoice_lines.sole.dup
      line.source_item_id += 1_000_000
      sample.association(:billing_invoice_lines).target = [ line ]
      sample.association(:billing_invoice_lines).loaded!
      error = assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample)
      end
      assert_equal "Lignes incohérentes", error.message

      fee = invoice.billing_invoice_fees.sole.dup
      fee.allocation_key = "different-synthetic-rate"
      sample.association(:billing_invoice_lines).target = invoice.billing_invoice_lines.to_a
      sample.association(:billing_invoice_fees).target = [ fee ]
      sample.association(:billing_invoice_fees).loaded!
      error = assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample)
      end
      assert_equal "Frais incohérents", error.message
    end
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "rejects a delivery line contradicting its accepted fiscal confirmation" do
    before = billing_state
    files_before = temporary_files
    ActsAsTenant.with_tenant(@shop) do
      sample = copy_with_source(@invoice) do |snapshot|
        snapshot.fetch("deliveries").sole.fetch("content").fetch("items").sole["quantity"] = "999"
      end
      error = assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:verify_confirmations!, [ sample ])
      end
      assert_equal "Confirmation fiscale incohérente", error.message
    end
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "rejects a fiscal snapshot without totals" do
    before = billing_state
    files_before = temporary_files
    ActsAsTenant.with_tenant(@shop) do
      sample = copy_with_source(@invoice) { }
      sample.fiscal_snapshot = @invoice.fiscal_snapshot.deep_dup
      sample.fiscal_snapshot.delete("totals")
      error = assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample)
      end
      assert_equal "Calcul fiscal incohérent", error.message
    end
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "refuses staff missing either exports or invoice draft permission before file creation" do
    before = billing_state
    files_before = temporary_files
    %w[exports invoice_drafts].each do |missing|
      staff = User.create!(email_address: "export-no-#{missing}-#{SecureRandom.hex(6)}@example.test",
        password: "password", email_verified_at: Time.current)
      ActsAsTenant.with_tenant(@shop) do
        member = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
        (%w[exports professional_customers invoice_drafts deliveries] - [ missing ]).each do |permission|
          member.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
        end
      end
      sign_in_as(staff)
      with_override(Tempfile, :create, ->(*) { flunk "A refused export must not create a temporary file" }) { export }
      assert_response(missing == "exports" ? :not_found : :forbidden)
      assert_not_includes response.body, '"not_accounting_format"'
    end
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "temporary file is deleted when writing fails" do
    files_before = temporary_files
    before = billing_state
    original = Tempfile.method(:create)
    test_instance = self
    with_override(Tempfile, :create, ->(*args, &block) {
      original.call(*args) do |file|
        test_instance.send(:with_override, file, :write, ->(*) { raise IOError, "Synthetic write failure" }) { block.call(file) }
      end
    }) do
      assert_raises(IOError) { export }
    end
    assert_equal files_before, temporary_files
    assert_equal before, billing_state
  end

  test "exports confirmed HT and TTC amounts with separately verified fees and rates" do
    ht = issue_synthetic_invoice(price: 100, basis: "ht", fee: 20, extra_rate: "10")
    ttc = issue_synthetic_invoice(price: 120, basis: "ttc", fee: 24)

    export
    assert_response :success
    documents = JSON.parse(response.body).fetch("documents").index_by { |document| document.fetch("id") }
    assert_equal 320, documents.fetch(ht.id).fetch("stored_amount_cents")
    assert_equal 374, documents.fetch(ht.id).dig("totals", "total_cents")
    assert_equal [ "10.0", "20.0" ], documents.fetch(ht.id).dig("totals", "rates").pluck("tax_rate_percent").sort
    assert_equal 264, documents.fetch(ttc.id).fetch("stored_amount_cents")
    assert_equal 264, documents.fetch(ttc.id).dig("totals", "total_cents")
    ActsAsTenant.with_tenant(@shop) do
      ambiguous_fee = copy_with_source(ht) do |snapshot|
        snapshot.fetch("deliveries").sole.fetch("content")["fee_price_basis"] = "ttc"
      end
      error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, ambiguous_fee) }
      assert_equal "Calcul fiscal non vérifiable", error.message
    end
  end

  test "keeps zero rate amounts only when their explicit bases and references are established" do
    invoice = issue_synthetic_invoice(price: 100, basis: "ht", rate: "0", reference: "Synthetic zero rate")
    export
    assert_response :success
    document = JSON.parse(response.body).fetch("documents").find { |item| item.fetch("id") == invoice.id }
    assert_equal 200, document.fetch("stored_amount_cents")
    assert_equal 200, document.dig("totals", "base_cents")
    assert_equal 0, document.dig("totals", "tax_cents")
    assert_equal 200, document.dig("totals", "total_cents")
  end

  test "reconciles tax rounded by rate instead of by line" do
    invoice = issue_synthetic_invoice(price: 3, gross: 3, basis: "ht")
    export
    assert_response :success
    document = JSON.parse(response.body).fetch("documents").find { |item| item.fetch("id") == invoice.id }
    assert_equal 6, document.fetch("stored_amount_cents")
    assert_equal 1, document.dig("totals", "tax_cents")
    assert_equal 7, document.dig("totals", "total_cents")
  end

  test "refuses an unconfirmed source without creating a partial file" do
    issue_synthetic_invoice(price: 100, basis: "ht", confirmed: false)
    before = billing_state
    files_before = temporary_files
    export
    assert_response :unprocessable_entity
    assert_not_includes response.body, @invoice.number.to_s
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "refuses mixed bases that the identified fiscal calculation cannot reconcile" do
    ActsAsTenant.with_tenant(@shop) do
      sample = copy_with_source(@invoice) do |snapshot|
        content = snapshot.fetch("deliveries").sole.fetch("content")
        line = content.fetch("items").sole.deep_dup
        line["id"] += 1_000_000
        line["unit_price_cents"] = 100
        line["line_total_cents"] = 200
        line["price_basis"] = "ht"
        line.fetch("price_rule")["fiscal"] = ProductPricing.fiscal_snapshot(
          price_cents: 100, price_basis: "ht", gross_unit_ht_cents: 100, discount_unit_ht_cents: nil,
          discount_percent: nil, tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable", tax_legal_reference: nil
        )
        content.fetch("items") << line
        content["subtotal_cents"] += 200
        content["total_cents"] += 200
        snapshot["subtotal_cents"] += 200
        snapshot["total_cents"] += 200
      end
      error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, sample) }
      assert_equal "Bases mixtes non vérifiables", error.message
    end
  end

  test "refuses missing line or fee bases even when tax is zero" do
    zero = issue_synthetic_invoice(price: 100, basis: "ht", rate: "0", reference: "Synthetic zero rate")
    fee_invoice = issue_synthetic_invoice(price: 100, basis: "ht", fee: 20)
    ActsAsTenant.with_tenant(@shop) do
      missing_line_basis = copy_with_source(zero) do |snapshot|
        snapshot.fetch("deliveries").sole.fetch("content").fetch("items").sole["price_basis"] = nil
      end
      missing_fee_basis = copy_with_source(fee_invoice) do |snapshot|
        snapshot.fetch("deliveries").sole.fetch("content")["fee_price_basis"] = nil
      end
      unknown_price_version = copy_with_source(zero) do |snapshot|
        snapshot.fetch("deliveries").sole.fetch("content").fetch("items").sole.dig("price_rule", "fiscal")["version"] = 2
      end
      [ missing_line_basis, missing_fee_basis, unknown_price_version ].each do |sample|
        error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, sample) }
        assert_equal "Calcul fiscal non vérifiable", error.message
      end
      mixed_fee = copy_with_source(fee_invoice) do |snapshot|
        snapshot.fetch("deliveries").sole.fetch("content")["fee_price_basis"] = "ttc"
      end
      error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, mixed_fee) }
      assert_equal "Bases mixtes non vérifiables", error.message
    end
  end

  test "rejects altered commercial amounts and fee provenance without changing documents" do
    invoice = issue_synthetic_invoice(price: 100, basis: "ht", fee: 20)
    before = billing_state
    ActsAsTenant.with_tenant(@shop) do
      sample = copy_with_source(invoice) { }
      sample.amount_cents += 1
      error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, sample) }
      assert_equal "Montant commercial incohérent", error.message
      sample.amount_cents = invoice.amount_cents
      sample.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
      sample.fiscal_snapshot.fetch("fees").first.fetch("item")["price_basis"] = "ttc"
      error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, sample) }
      assert_equal "Calcul fiscal incohérent", error.message
      sample.fiscal_snapshot = invoice.fiscal_snapshot.deep_dup
      sample.fiscal_snapshot.fetch("totals")["tax_cents"] += 1
      error = assert_raises(SellerBillingSyntheticExport::Invalid) { SellerBillingSyntheticExport.send(:document_data!, sample) }
      assert_equal "Calcul fiscal incohérent", error.message
    end
    assert_equal before, billing_state
  end

  test "inaccessible sources do not produce a partial export" do
    before = billing_state
    files_before = temporary_files
    original = BillingDocumentPolicy::Scope.method(:new)
    with_override(BillingDocumentPolicy::Scope, :new, ->(*args) {
      original.call(*args).tap { |scope| scope.define_singleton_method(:resolve) { BillingDocument.none } }
    }) { export }

    assert_response :unprocessable_entity
    assert_not_includes response.body, @invoice.id.to_s
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "credit export reads full HT TTC multi-rate fees and zero tax without changing billing" do
    ht = issue_synthetic_invoice(price: 100, basis: "ht", fee: 20, extra_rate: "10")
    ttc = issue_synthetic_invoice(price: 120, basis: "ttc", fee: 24)
    zero = issue_synthetic_invoice(price: 100, basis: "ht", rate: "0", reference: "Synthetic zero rate")
    credits = [ ht, ttc, zero ].map { |invoice| create_total_credit(invoice) }
    before = billing_state
    files_before = temporary_files

    export
    assert_response :success
    documents = JSON.parse(response.body).fetch("documents").index_by { |document| document.fetch("id") }
    credits.zip([ ht, ttc, zero ]).each do |credit, invoice|
      result = documents.fetch(credit.id)
      assert_equal "credit", result.fetch("kind")
      assert_equal invoice.id, result.fetch("original_invoice_id")
      assert_equal invoice.amount_cents, result.fetch("stored_amount_cents")
      assert_equal invoice.fiscal_snapshot.fetch("totals").slice("base_cents", "tax_cents", "total_cents", "rates"),
        result.fetch("totals")
    end
    assert_equal 0, documents.fetch(credits.last.id).dig("totals", "tax_cents")
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "credit export checks an authorized original outside the requested period" do
    credit = create_total_credit(@invoice, issued_on: @invoice.issued_on + 1.day)
    before = billing_state
    post seller_billing_synthetic_export_path, params: { from: credit.issued_on.iso8601, to: credit.issued_on.iso8601 }
    assert_response :success
    assert_equal [ credit.id ], JSON.parse(response.body).fetch("documents").pluck("id")
    assert_equal before, billing_state

    original = BillingDocumentPolicy::Scope.method(:new)
    files_before = temporary_files
    excluded_id = @invoice.id
    with_override(BillingDocumentPolicy::Scope, :new, ->(*args) {
      original.call(*args).tap do |scope|
        resolved = scope.resolve
        scope.define_singleton_method(:resolve) { resolved.where.not(id: excluded_id) }
      end
    }) do
      post seller_billing_synthetic_export_path, params: { from: credit.issued_on.iso8601, to: credit.issued_on.iso8601 }
    end
    assert_response :unprocessable_entity
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "credit export refuses partial or inconsistent in-memory sources" do
    credit = create_total_credit(@invoice)
    before = billing_state
    ActsAsTenant.with_tenant(@shop) do
      sample = credit.dup
      sample.id = credit.id
      row = credit.billing_credit_lines.sole.dup
      row.quantity /= 2
      sample.association(:billing_credit_lines).target = [ row ]
      sample.association(:billing_credit_lines).loaded!
      sample.association(:billing_credit_fees).target = credit.billing_credit_fees.to_a
      sample.association(:billing_credit_fees).loaded!
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample, original: @invoice)
      end

      sample = credit.dup
      sample.id = credit.id
      sample.legal_snapshot = credit.legal_snapshot.deep_dup
      sample.legal_snapshot.fetch("customer")["name"] = "Different synthetic customer"
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample, original: @invoice)
      end
      sample.legal_snapshot = credit.legal_snapshot
      sample.fiscal_snapshot = credit.fiscal_snapshot.deep_dup
      sample.fiscal_snapshot.fetch("after_reduction").fetch("rates").first["base_cents"] += 1
      sample.snapshot = sample.fiscal_snapshot
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample, original: @invoice)
      end
    end
    assert_equal before, billing_state
  end

  test "credit export refuses an unconfirmed original without leaving a file" do
    invoice = issue_synthetic_invoice(price: 100, basis: "ht", confirmed: false)
    create_total_credit(invoice)
    before = billing_state
    files_before = temporary_files
    export
    assert_response :unprocessable_entity
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "credit export rejects changed rows fees and historical identity in memory" do
    invoice = issue_synthetic_invoice(price: 100, basis: "ht", fee: 20)
    credit = create_total_credit(invoice)
    before = billing_state
    ActsAsTenant.with_tenant(@shop) do
      sample = credit.dup
      sample.id = credit.id
      fee = credit.billing_credit_fees.sole.dup
      fee.commercial_cents += 1
      sample.association(:billing_credit_lines).target = credit.billing_credit_lines.to_a
      sample.association(:billing_credit_lines).loaded!
      sample.association(:billing_credit_fees).target = [ fee ]
      sample.association(:billing_credit_fees).loaded!
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, sample, original: invoice)
      end

      historical = invoice.dup
      historical.id = invoice.id
      historical.legal_snapshot = invoice.legal_snapshot.deep_dup.merge("version" => 2)
      assert_raises(SellerBillingSyntheticExport::Invalid) do
        SellerBillingSyntheticExport.send(:document_data!, credit, original: historical)
      end
    end
    assert_equal before, billing_state
  end

  test "credit export holds original and credit key locks on a separate connection" do
    credit = create_total_credit(@invoice)
    main_pid = nil
    other_pid = nil
    lock_results = nil
    original = Tempfile.method(:create)
    ids = [ @invoice.id, credit.id ]
    with_override(Tempfile, :create, ->(*args, &block) {
      main_pid = ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
      other_pid, lock_results = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          pid = connection.select_value("SELECT pg_backend_pid()")
          results = ids.map do |id|
            begin
              connection.select_value("SELECT id FROM billing_documents WHERE id = #{Integer(id)} FOR KEY SHARE NOWAIT")
              :unlocked
            rescue ActiveRecord::LockWaitTimeout
              :locked
            end
          end
          [ pid, results ]
        end
      end.value
      original.call(*args, &block)
    }) { export }
    assert_response :success
    assert_not_equal main_pid, other_pid
    assert_equal [ :locked, :locked ], lock_results
  end

  test "credit export refuses a changed customer identity without a residual file" do
    create_total_credit(@invoice)
    ActsAsTenant.with_tenant(@shop) { @customer.update!(name: "Changed synthetic customer") }
    before = billing_state
    files_before = temporary_files
    export
    assert_response :unprocessable_entity
    assert_equal before, billing_state
    assert_equal files_before, temporary_files
  end

  test "credit export respects staff permissions and revocation" do
    credit = create_total_credit(@invoice)
    staff = User.create!(email_address: "credit-export-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    membership = ActsAsTenant.with_tenant(@shop) do
      member = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[exports professional_customers invoice_drafts].each do |permission|
        member.permissions.create!(permission: permission, granted_by: @seller, granted_at: Time.current)
      end
      member
    end
    sign_in_as(staff)
    export
    assert_response :forbidden
    ActsAsTenant.with_tenant(@shop) do
      membership.permissions.create!(permission: "deliveries", granted_by: @seller, granted_at: Time.current)
    end
    export
    assert_response :success
    assert_includes JSON.parse(response.body).fetch("documents").pluck("id"), credit.id
    ActsAsTenant.with_tenant(@shop) { membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @seller) }
    export
    assert_not_equal 200, response.status
    assert_not_includes response.body, credit.number.to_s
  end

  test "credit export reconciles full per-rate totals with rounded tax" do
    invoice = issue_synthetic_invoice(price: 3, gross: 3, basis: "ht")
    credit = create_total_credit(invoice)
    export
    assert_response :success
    row = JSON.parse(response.body).fetch("documents").find { |document| document.fetch("id") == credit.id }
    assert_equal 6, row.fetch("stored_amount_cents")
    assert_equal 1, row.dig("totals", "tax_cents")
    assert_equal 7, row.dig("totals", "total_cents")
    assert credit.fiscal_snapshot.fetch("after_reduction").fetch("rates").all? { |rate|
      rate.fetch("base_cents").zero? && rate.fetch("tax_cents").zero?
    }
  end

  test "credit export never exposes another shop credit" do
    credit = create_total_credit(@invoice)
    other = User.create!(email_address: "credit-export-other-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    sign_in_as(other)
    export
    assert_response :success
    assert_empty JSON.parse(response.body).fetch("documents")
    assert_not_includes response.body, credit.number.to_s
  end

  test "credit export reconciles multi-rate amounts and apportioned HT fees" do
    invoice = issue_synthetic_invoice(price: 101, gross: 101, basis: "ht", fee: 21, extra_rate: "10")
    credit = create_total_credit(invoice)
    export
    assert_response :success
    row = JSON.parse(response.body).fetch("documents").find { |document| document.fetch("id") == credit.id }
    assert_equal invoice.amount_cents, row.fetch("stored_amount_cents")
    assert_equal invoice.fiscal_snapshot.fetch("totals").slice("base_cents", "tax_cents", "total_cents", "rates"),
      row.fetch("totals")
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { credit.billing_credit_fees.size }
    assert credit.fiscal_snapshot.fetch("after_reduction").fetch("rates").all? { |rate|
      rate.fetch("base_cents").zero? && rate.fetch("tax_cents").zero?
    }
  end

  test "credit export fixture respects the existing credit budget guard" do
    create_total_credit(@invoice)
    before = billing_state
    assert_raises(BillingWorkflow::Invalid) { create_total_credit(@invoice) }
    assert_equal before, billing_state
  end

  private
    def create_total_credit(invoice, issued_on: invoice.issued_on)
      ActsAsTenant.with_tenant(@shop) do
        SellerBillingSyntheticExport.require_enabled!
        BillingWorkflow.send(:require_database_guards!)
        original_lines = invoice.billing_invoice_lines.to_a
        original_fees = invoice.billing_invoice_fees.to_a
        totals = invoice.fiscal_snapshot.fetch("totals")
        fiscal = BillingFiscalCalculation.credit!(
          originals: original_lines.map { |row| row.data.merge("original_line_id" => row.id) },
          lines: original_lines.map { |row| { original_line_id: row.id, quantity: row.quantity.to_s("F") } },
          original_fees: original_fees.map { |row| row.data.merge("original_fee_id" => row.id) },
          fees: original_fees.map { |row| { original_fee_id: row.id, commercial_cents: row.commercial_cents } },
          expected: totals.slice("base_cents", "tax_cents", "total_cents").symbolize_keys
        )
        credits = invoice.credits.to_a
        BillingWorkflow.send(:check_credit_budgets!, invoice: invoice, original_lines: original_lines,
          original_fees: original_fees, fiscal: fiscal, amount: invoice.amount_cents, credits: credits)
        fiscal["after_reduction"] = BillingWorkflow.send(:after_reduction!, invoice: invoice, credits: credits, fiscal: fiscal)
        legal = BillingLegalSnapshot.credit!(confirmation: synthetic_identity_confirmation(invoice), invoice: invoice,
          issuer: invoice.issuer_snapshot, customer: @customer, actor: @seller,
          credit_intention: "original_invoice", snapshot_version: 4)
        BillingDocument.transaction do
          credit = BillingDocument.create!(shop: @shop, billing_issuer: @issuer, kind: "credit",
            original_invoice: invoice, original_kind: "invoice", request_key: SecureRandom.uuid,
            number: 9_000_000_000_000 + invoice.id, amount_cents: invoice.amount_cents, issued_on: issued_on,
            snapshot: fiscal, fiscal_snapshot: fiscal, issuer_snapshot: invoice.issuer_snapshot, legal_snapshot: legal)
          fiscal.fetch("lines").each do |line|
            BillingCreditLine.create!(shop: @shop, billing_document: credit, original_invoice: invoice,
              billing_invoice_line_id: line.fetch("original_line_id"), quantity: line.fetch("quantity"),
              base_cents: line.fetch("base_cents"), commercial_cents: line.fetch("commercial_cents"), data: line)
          end
          fiscal.fetch("fees").each do |fee|
            BillingCreditFee.create!(shop: @shop, billing_document: credit, original_invoice: invoice,
              billing_invoice_fee_id: fee.fetch("original_fee_id"), base_cents: fee.fetch("base_cents"),
              commercial_cents: fee.fetch("commercial_cents"), data: fee)
          end
          credit
        end
      end
    end

    def copy_with_source(invoice)
      snapshot = invoice.snapshot.deep_dup
      yield snapshot
      sample = invoice.dup
      sample.id = invoice.id
      sample.snapshot = snapshot
      version = invoice.invoice_draft_version.dup
      version.id = invoice.invoice_draft_version_id
      version.snapshot = snapshot
      notes = invoice.delivery_notes.map do |original|
        note = original.dup
        note.id = original.id
        note.snapshot = snapshot.fetch("deliveries").find { |delivery| delivery.fetch("note_id") == original.id }.fetch("content")
        note.association(:order).target = original.order
        note
      end
      sample.association(:invoice_draft).target = invoice.invoice_draft
      sample.association(:invoice_draft_version).target = version
      sample.association(:delivery_notes).target = notes
      sample.association(:delivery_notes).loaded!
      sample.association(:billing_document_deliveries).target = invoice.billing_document_deliveries.to_a
      sample.association(:billing_document_deliveries).loaded!
      sample
    end

    def issue_synthetic_invoice(price:, basis:, gross: 100, fee: 0, rate: "20", reference: nil, extra_rate: nil, confirmed: true)
      previous_confirmation = Rails.configuration.x.fiscal_confirmation_enabled
      Rails.configuration.x.fiscal_confirmation_enabled = confirmed
      ActsAsTenant.with_tenant(@shop) do
        @product.price_rules.where(customer_type: "professional", superseded_at: nil).update_all(superseded_at: Time.current)
        @product.update!(tax_rate_percent: rate, tax_treatment: "taxable", tax_legal_reference: reference)
        @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
          price_cents: price, price_basis: basis, gross_unit_ht_cents: gross)
        @slot.fulfillment_point.update!(fee_cents: fee, fee_price_basis: fee.positive? ? basis : nil)
        @cart.cart_items.create!(product: @product, quantity: 2)
        if extra_rate
          product = Product.create!(name: "Synthetic extra", unit_code: "piece", minimum_quantity: 1, quantity_step: 1,
            published: true, tax_rate_percent: extra_rate, tax_treatment: "taxable")
          product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
            price_cents: 100, price_basis: "ht", gross_unit_ht_cents: 100)
          product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 100)
          ProductInventory.adjust!(product: product, quantity: 1, movement_type: "receipt", reason: "Synthetic", actor: @seller)
          @cart.cart_items.create!(product: product, quantity: 1)
        end
        order = submit_professional_order
        deliver_professional_order(order)
        note = order.reload.delivery_note
        Current.session = @seller_session
        draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
          month: note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ note.id ], key: SecureRandom.uuid)
        version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
        BillingWorkflow.send(:issue_document!, actor: @seller, draft_id: draft.id, version_id: version.id,
          request_key: SecureRandom.uuid, legal_details: synthetic_billing_details(customer: @customer, notes: [ note ]))
      end
    ensure
      Rails.configuration.x.fiscal_confirmation_enabled = previous_confirmation
    end

    def with_override(target, name, replacement)
      original = target.method(name)
      target.define_singleton_method(name, replacement)
      yield
    ensure
      target.define_singleton_method(name, original) if original
    end

    def date
      @invoice.issued_on.iso8601
    end

    def export
      post seller_billing_synthetic_export_path, params: { from: date, to: date }
    end

    def billing_state
      ActsAsTenant.with_tenant(@shop) do
        [ BillingDocument.count, BillingDocumentFile.count, @issuer.reload.next_number,
          ActiveRecord::Base.connection.select_rows("SELECT last_value, is_called FROM billing_documents_id_seq") ]
      end
    end

    def temporary_files
      Dir.glob(File.join(Dir.tmpdir, "billing-export-test-*.json")).sort
    end
end

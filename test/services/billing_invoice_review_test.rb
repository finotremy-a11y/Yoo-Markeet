require_relative "billing_b2b_delivery_proof_integration_test"

class BillingInvoiceReviewTest < BillingB2bDeliveryProofIntegrationTest
  setup do
    @previous_review_flags = %w[BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST BILLING_DEFINITIVE_ORIGINAL_TEST].to_h do |name|
      [ name, ENV[name] ]
    end
    @previous_review_flags.each_key { |name| ENV[name] = "1" }
    record_proof
    proof_view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: proof_view.view_event_id,
      request_key: SecureRandom.uuid)
    @review_draft = prepare
    @review_version = generate(@review_draft)
    issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
      legal_identity: @legal_details.fetch(:issuer).stringify_keys)
    BillingIssuerShop.find_by!(shop: @shop).update!(billing_issuer_id: issuer.id)
    @issuer = issuer
  end

  teardown do
    @previous_review_flags&.each do |name, value|
      value.nil? ? ENV.delete(name) : ENV[name] = value
    end
  end

  test "review requires explicit confirmation and binds the session" do
    before = issuance_state
    review = review_invoice
    assert_equal before, issuance_state
    error = assert_raises(BillingWorkflow::Invalid) { confirm_invoice(review.token, confirmed: false) }
    assert_equal :review_confirmation_required, error.code
    error = assert_raises(BillingWorkflow::Invalid) { confirm_invoice("#{review.token}x") }
    assert_equal :stale_review, error.code
    other_session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.session = other_session
    error = assert_raises(BillingWorkflow::Invalid) { confirm_invoice(review.token) }
    assert_equal :stale_review, error.code
    assert_equal before, issuance_state
  end

  test "review refuses a changed customer or billing address before numbering" do
    review = review_invoice
    address = @customer.professional_addresses.find(@legal_details.fetch(:customer).fetch(:billing_address_id))
    address.update!(address: "Changed synthetic billing address")
    before = issuance_state
    error = assert_raises(BillingWorkflow::Invalid) { confirm_invoice(review.token) }
    assert_equal :stale_review, error.code
    assert_equal before, issuance_state
  end

  test "review refuses a new draft version and contested proof" do
    review = review_invoice
    generate(@review_draft)
    before = issuance_state
    error = assert_raises(BillingWorkflow::Invalid) { confirm_invoice(review.token) }
    assert_equal :stale_version, error.code
    assert_equal before, issuance_state

    @review_version = @review_draft.invoice_draft_versions.order(number: :desc).first
    review = review_invoice
    BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
    before = issuance_state
    error = assert_raises(BillingWorkflow::Invalid) { confirm_invoice(review.token) }
    assert_equal :delivery_proof_unverified, error.code
    assert_equal before, issuance_state
  end

  test "review creates only a guarded test document after unchanged confirmation" do
    review = review_invoice
    number = @issuer.reload.next_number
    emails = ActionMailer::Base.deliveries.size
    document = confirm_invoice(review.token)
    assert_equal number, document.number
    assert_equal number + 1, @issuer.reload.next_number
    assert_equal 5, document.legal_snapshot.fetch("version")
    file = BillingDocumentFile.find_by!(billing_document: document, kind: "definitive_original_pdf")
    BillingOriginalIssuanceWorkflow.verify_test_mark!(file.verified_bytes!)
    assert_equal emails, ActionMailer::Base.deliveries.size
  end

  test "review_ui requires a separate explicit confirmation and creates a test document" do
    before = issuance_state
    browser = review_browser(@seller_session)
    continuation = prepare_review_form(browser)
    assert_equal before, issuance_state
    browser.post review_path + "/review", params: review_form_parameters(continuation)
    assert_equal 200, browser.response.status
    document = Nokogiri::HTML(browser.response.body)
    assert_includes browser.response.body, I18n.t("billing_invoice_review.review_title")
    assert document.at_css("form[action$='/billing_review/confirm'][data-turbo='false']")
    assert_equal "", document.at_css("#review_final_confirmed option")["value"]
    token = document.at_css("input[name='billing_invoice_review[token]']")["value"]
    assert_equal before, issuance_state

    browser.post review_path + "/confirm", params: {
      billing_invoice_review: { token:, confirmed: "false" }, shop_context_version: 1
    }
    assert_equal 422, browser.response.status
    assert_equal before, issuance_state
    browser.post review_path + "/confirm", params: {
      billing_invoice_review: { token:, confirmed: "true" }, shop_context_version: 1
    }
    assert_equal 200, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_review.confirmed_title")
    assert_equal before.fetch(:documents) + 1, BillingDocument.count
  end

  test "review_ui rejects changed sources and another shop without creating a document" do
    browser = review_browser(@seller_session)
    continuation = prepare_review_form(browser)
    input = review_form_parameters(continuation)
    browser.post review_path + "/review", params: input
    assert_equal 200, browser.response.status
    token = Nokogiri::HTML(browser.response.body).at_css("input[name='billing_invoice_review[token]']")["value"]
    address = @customer.professional_addresses.find(@legal_details.fetch(:customer).fetch(:billing_address_id))
    address.update!(address: "Changed synthetic billing address")
    before = issuance_state
    browser.post review_path + "/confirm", params: {
      billing_invoice_review: { token:, confirmed: "true" }, shop_context_version: 1
    }
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_review.errors.stale_review")
    error_page = Nokogiri::HTML(browser.response.body)
    assert error_page.at_css("[role='alert']")
    assert error_page.at_css("a[href='/seller/invoice_drafts/#{@review_draft.id}/billing_preview/new']")
    assert_equal before, issuance_state

    outsider = User.create!(email_address: "review-outsider-#{SecureRandom.hex(6)}@example.test",
      password: "synthetic-password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: outsider, status: "accepted")
    other_shop = Shop.create!(user: outsider, seller_application: application, name: "Other synthetic shop")
    other_session = outsider.sessions.create!(selected_shop_id: other_shop.id, shop_context_version: 1)
    other_browser = review_browser(other_session)
    other_browser.post review_path + "/confirm", params: {
      billing_invoice_review: { token:, confirmed: "true" }, shop_context_version: 1
    }
    assert_equal 404, other_browser.response.status
    assert_equal before, issuance_state
  end

  test "review_ui rejects contradictory fields and retains entered values" do
    browser = review_browser(@seller_session)
    continuation = prepare_review_form(browser)
    before = issuance_state
    input = review_form_parameters(continuation)
    input[:billing_invoice_review][:discount][:rate_percent] = "5"
    browser.post review_path + "/review", params: input
    assert_equal 422, browser.response.status
    document = Nokogiri::HTML(browser.response.body)
    assert document.at_css("form[action$='/billing_review/review'][data-turbo='false']")
    assert document.at_css("[role=alert]")
    assert_equal "5", document.at_css("#review_discount_rate_percent")["value"]
    assert_equal before, issuance_state
  end

  test "review_ui refuses an expired or stale preparation" do
    browser = review_browser(@seller_session)
    continuation = prepare_review_form(browser)
    before = issuance_state
    travel 16.minutes do
      browser.post review_path + "/review", params: review_form_parameters(continuation)
      assert_equal 422, browser.response.status
      assert_includes browser.response.body, I18n.t("billing_invoice_review.errors.stale_review")
    end
    assert_equal before, issuance_state

    address = @customer.professional_addresses.find(@legal_details.fetch(:customer).fetch(:billing_address_id))
    address.update!(address: "Changed after preparation")
    browser.post review_path + "/review", params: review_form_parameters(continuation)
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_review.errors.stale_review")
    assert_equal before, issuance_state
  end

  test "review_ui blocks uncertain GAEC fields instead of inventing them" do
    issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid,
      legal_identity: { "name" => "Synthetic GAEC", "legal_form" => "GAEC" })
    BillingIssuerShop.find_by!(shop: @shop).update!(billing_issuer_id: issuer.id)
    @issuer = issuer
    browser = review_browser(@seller_session)
    continuation = prepare_review_form(browser)
    before = issuance_state
    document = Nokogiri::HTML(browser.response.body)
    assert_includes browser.response.body, I18n.t("billing_invoice_review.protected_identity_missing")
    assert document.at_css("button[type=submit][disabled]")
    assert_nil document.at_css("#review_issuer_capital")
    browser.post review_path + "/review", params: review_form_parameters(continuation)
    assert_equal 422, browser.response.status
    assert_equal before, issuance_state
  end

  test "review_ui blocks blank immutable issuer fields" do
    identity = @legal_details.fetch(:issuer).stringify_keys.merge("address" => "")
    issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: identity)
    BillingIssuerShop.find_by!(shop: @shop).update!(billing_issuer_id: issuer.id)
    @issuer = issuer
    browser = review_browser(@seller_session)
    continuation = prepare_review_form(browser)
    before = issuance_state
    document = Nokogiri::HTML(browser.response.body)
    assert_includes browser.response.body, I18n.t("billing_invoice_review.immutable_identity_missing")
    assert document.at_css("button[type=submit][disabled]")
    assert_nil document.at_css("#review_issuer_address")
    input = review_form_parameters(continuation)
    input[:billing_invoice_review][:issuer] = { address: "Attempted replacement" }
    browser.post review_path + "/review", params: input
    assert_equal 422, browser.response.status
    assert_equal before, issuance_state
  end

  test "review_ui denies a collaborator with draft access" do
    owner = review_browser(@seller_session)
    continuation = prepare_review_form(owner)
    staff = User.create!(email_address: "review-staff-#{SecureRandom.hex(6)}@example.test",
      password: "synthetic-password", email_verified_at: Time.current)
    membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
    %w[professional_customers invoice_drafts].each do |permission|
      membership.permissions.create!(permission:, granted_by: @seller, granted_at: Time.current)
    end
    staff_session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    before = issuance_state
    browser = review_browser(staff_session)
    browser.post review_path + "/prepare", params: {
      billing_invoice_review: { continuation: }, shop_context_version: 1
    }
    assert_equal 404, browser.response.status
    assert_equal before, issuance_state
  end

  test "legacy_invoice_route refuses a new request without review" do
    before = issuance_state
    browser = review_browser(@seller_session)
    browser.post legacy_invoice_path, params: legacy_invoice_parameters(SecureRandom.uuid), as: :json
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_review.errors.review_required")
    assert_equal before, issuance_state
  end

  test "legacy_invoice_route replays an existing request but rejects changed input and another key" do
    key = SecureRandom.uuid
    document = BillingOriginalIssuanceWorkflow.issue!(actor: @seller, draft_id: @review_draft.id,
      version_id: @review_version.id, request_key: key, legal_details: @legal_details)
    before = issuance_state
    browser = review_browser(@seller_session)
    browser.post legacy_invoice_path, params: legacy_invoice_parameters(key), as: :json
    assert_equal 200, browser.response.status
    assert_equal document.id, browser.response.parsed_body.fetch("id")
    assert_equal before, issuance_state

    changed = legacy_invoice_parameters(key)
    changed[:billing_invoice][:legal_details][:customer][:address] = "Different synthetic address"
    browser.post legacy_invoice_path, params: changed, as: :json
    assert_equal 422, browser.response.status
    assert_equal before, issuance_state
    browser.post legacy_invoice_path, params: legacy_invoice_parameters(SecureRandom.uuid), as: :json
    assert_equal 422, browser.response.status
    assert_includes browser.response.body, I18n.t("billing_invoice_review.errors.review_required")
    assert_equal before, issuance_state
  end

  test "legacy_invoice_route replays an existing V4 document without creating another" do
    key = SecureRandom.uuid
    original = BillingLegalSnapshot.method(:invoice!)
    document = begin
      BillingLegalSnapshot.define_singleton_method(:invoice!) do |**arguments|
        original.call(**arguments.merge(snapshot_version: 4, fresh_payment: nil))
      end
      BillingOriginalIssuanceWorkflow.issue!(actor: @seller, draft_id: @review_draft.id,
        version_id: @review_version.id, request_key: key, legal_details: @legal_details)
    ensure
      BillingLegalSnapshot.define_singleton_method(:invoice!, original)
    end
    assert_equal 4, document.legal_snapshot.fetch("version")
    before = issuance_state
    input = legacy_invoice_parameters(key)
    input[:billing_invoice][:legal_details].delete(:fresh_produce)
    browser = review_browser(@seller_session)
    browser.post legacy_invoice_path, params: input, as: :json
    assert_equal 200, browser.response.status
    assert_equal document.id, browser.response.parsed_body.fetch("id")
    assert_equal before, issuance_state
  end

  test "legacy_invoice_route serializes a concurrent reviewed creation and exact replay" do
    review = review_invoice
    payload = BillingInvoiceReview.send(:verifier).verified(review.token, purpose: BillingInvoiceReview::PURPOSE)
    key = payload.fetch("request_key")
    checked = Queue.new
    release = Queue.new
    contender = Queue.new
    first_result = Queue.new
    second_result = Queue.new
    workers = []
    before = issuance_state
    emails = ActionMailer::Base.deliveries.size
    other_session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    workers << Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        trace = TracePoint.new(:return) do |event|
          next unless event.self.equal?(BillingWorkflow) && event.method_id == :issuer_for!

          trace.disable
          checked << connection.select_value("SELECT pg_backend_pid()").to_i
          Timeout.timeout(20) { release.pop }
        end
        trace.enable do
          browser = review_browser(@seller_session)
          browser.post review_path + "/confirm", params: {
            billing_invoice_review: { token: review.token, confirmed: "true" }, shop_context_version: 1
          }
          first_result << browser.response.status
        end
      end
    rescue StandardError => error
      first_result << error
    end
    owner_pid = Timeout.timeout(10) { checked.pop }
    workers << Thread.new do
      ApplicationRecord.connection_pool.with_connection do |connection|
        contender << connection.select_value("SELECT pg_backend_pid()").to_i
        browser = review_browser(other_session)
        browser.post legacy_invoice_path, params: legacy_invoice_parameters(key), as: :json
        second_result << [ browser.response.status, browser.response.parsed_body ]
      end
    rescue StandardError => error
      second_result << error
    end
    contender_pid = Timeout.timeout(10) { contender.pop }
    ApplicationRecord.uncached do
      Timeout.timeout(10) do
        until ApplicationRecord.connection.select_value("SELECT #{owner_pid} = ANY(pg_blocking_pids(#{contender_pid}))")
          sleep 0.05
        end
      end
    end
    assert_raises(ThreadError) { second_result.pop(true) }
    release << true
    first = Timeout.timeout(10) { first_result.pop }
    second = Timeout.timeout(10) { second_result.pop }
    raise first if first.is_a?(Exception)
    raise second if second.is_a?(Exception)
    assert_equal 200, first
    assert_equal 200, second.first
    browser = review_browser(@seller_session)
    browser.post legacy_invoice_path, params: legacy_invoice_parameters(key), as: :json
    assert_equal 200, browser.response.status
    assert_equal before.fetch(:documents) + 1, BillingDocument.count
    assert_equal before.fetch(:number) + 1, @issuer.reload.next_number
    assert_equal emails, ActionMailer::Base.deliveries.size
  ensure
    release << true if release
    workers&.each { |thread| thread.join(12) }
  end

  private
    def legacy_invoice_path
      "/seller/invoice_drafts/#{@review_draft.id}/billing_invoices"
    end

    def legacy_invoice_parameters(key)
      {
        shop_context_version: 1,
        billing_invoice: { version_id: @review_version.id, request_key: key, legal_details: @legal_details.deep_dup }
      }
    end

    def review_path
      "/seller/invoice_drafts/#{@review_draft.id}/billing_review"
    end

    def review_browser(user_session)
      browser = ActionDispatch::Integration::Session.new(Rails.application)
      cookie_jar = ActionDispatch::TestRequest.create.cookie_jar
      cookie_jar.signed[:session_id] = user_session.id
      browser.cookies["session_id"] = cookie_jar[:session_id]
      browser
    end

    def prepare_review_form(browser)
      fresh = @legal_details.fetch(:fresh_produce).deep_dup.except(:late_approval)
      browser.post "/seller/invoice_drafts/#{@review_draft.id}/billing_preview", params: {
        billing_invoice_preview: { version_id: @review_version.id, fresh_produce: fresh }, shop_context_version: 1
      }
      assert_equal 200, browser.response.status
      continuation = Nokogiri::HTML(browser.response.body).at_css("input[name='billing_invoice_review[continuation]']")["value"]
      browser.post review_path + "/prepare", params: {
        billing_invoice_review: { continuation: }, shop_context_version: 1
      }
      assert_equal 200, browser.response.status
      document = Nokogiri::HTML(browser.response.body)
      assert_empty document.css("input[type=checkbox]:checked")
      assert document.css("select").all? { |select| select.at_css("option")["value"].blank? }
      assert document.css("input, select, textarea").reject { |field| %w[hidden submit].include?(field["type"]) }.all? { |field|
        field["id"].present? && document.at_css("label[for='#{field["id"]}']")
      }
      continuation
    end

    def review_form_parameters(continuation)
      customer = @legal_details.fetch(:customer)
      {
        shop_context_version: 1, billing_invoice_review: {
          continuation:,
          customer: customer.except(:name),
          deliveries: [ {
            note_id: @note.id, address: "Synthetic delivery address",
            purchase_order_status: "none", purchase_order_references: "",
            validation_reference: "Synthetic due date reference", source_terms_confirmed: "true"
          } ],
          discount: { kind: "none", rate_percent: "", base: "", until_on: "" },
          late_penalty: { kind: "fixed_annual_rate", rate_percent: "10", validation_reference: "Synthetic terms" },
          operation_confirmed: "true", customer_vat_number: "", gaec: { status: "not_gaec" }
        }
      }
    end

    def review_invoice
      BillingInvoiceReview.review!(actor: @seller, draft_id: @review_draft.id, version_id: @review_version.id,
        legal_details: @legal_details)
    end

    def confirm_invoice(token, confirmed: true)
      BillingInvoiceReview.confirm!(actor: @seller, draft_id: @review_draft.id, token:, confirmed:)
    end
end

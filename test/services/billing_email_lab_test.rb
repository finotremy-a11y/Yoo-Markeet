require_relative "billing_workflow_test"

class BillingEmailLabFixtures < BillingWorkflowFixtures
  @billing_fixture_class = true

  def setup
    super
    @previous_mail_lab = Rails.configuration.x.billing_mail_lab_enabled
    Rails.configuration.x.billing_mail_lab_enabled = true
    @invoice = issue
    context { @contact.update!(email_address: "recipient@example.invalid") }
    @payload = "SYNTHETIC PAYLOAD - NOT AN INVOICE".b
    @file = context do
      BillingDocumentFile.create!(shop: @scenario.fetch(:shop), billing_document: @invoice,
        kind: "synthetic_payload", media_type: "application/octet-stream", content: @payload,
        byte_size: @payload.bytesize, sha256: Digest::SHA256.hexdigest(@payload))
    end
    @eligibility = { "issuer_category" => "sme", "issuer_established" => true, "recipient_kind" => "professional",
      "recipient_established" => true, "recipient_taxable" => true, "operation" => "domestic_goods",
      "consent" => true, "evidence" => "Synthetic evidence", "review_on" => "2027-06-01" }
    grant_test_consent!
  end

  def teardown
    Rails.configuration.x.billing_mail_lab_enabled = @previous_mail_lab
    super
  end

  def register_email(key: SecureRandom.uuid, eligibility: @eligibility, file: @file)
    context do
      BillingEmailLab.register!(actor: @scenario.fetch(:seller), document_id: @invoice.id, file_id: file.id,
        contact_id: @contact.id, request_key: key, eligibility:)
    end
  end

  def simulate_email(request, outcome:)
    context { BillingEmailLab.simulate!(actor: @scenario.fetch(:seller), delivery_id: request.id, outcome:) }
  end

  def grant_test_consent!(scenario: @scenario, contact_id: nil, scope: "invoice_and_credit")
    context(scenario) do
      customer_id = scenario.fetch(:draft).professional_customer_id
      contact = ProfessionalContact.lock.find_by!(id: contact_id, shop_id: scenario.fetch(:shop).id,
        professional_customer_id: customer_id) if contact_id
      contact ||= ProfessionalContact.lock.find_by!(shop_id: scenario.fetch(:shop).id,
        professional_customer_id: customer_id, archived_at: nil)
      unless BillingEmailLab.send(:synthetic_address?, contact.email_address)
        contact.update!(email_address: "recipient-#{contact.id}@example.invalid")
      end
      digest = Digest::SHA256.hexdigest(contact.email_address)
      latest = BillingEmailConsentEvent.latest_for(shop_id: scenario.fetch(:shop).id, customer_id:,
        contact_id: contact.id, recipient_digest: digest, document_kind: "invoice")
      next latest if latest&.event_type == "granted" &&
        (latest.validity_kind == "no_expiry" || latest.valid_until > Time.current)

      now = Time.current
      BillingEmailConsentWorkflow.grant!(actor: scenario.fetch(:seller), customer_id:, contact_id: contact.id,
        scope:, evidence_reference: "TEST:protected-proof:#{SecureRandom.uuid}",
        consent_text_version: "TEST:synthetic-v1", evidence_verified_by: scenario.fetch(:seller),
        consented_at: now - 1.minute, validity_kind: "expires", valid_until: now + 3.years,
        request_key: SecureRandom.uuid)
    end
  end
end

class BillingEmailLabTest < BillingEmailLabFixtures
  test "email lab returns only the archived synthetic bytes and freezes one simulated request" do
    key = SecureRandom.uuid
    request = register_email(key:)
    assert_equal request.id, register_email(key:).id
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    deliveries_before = ActionMailer::Base.deliveries.dup
    assert_equal @payload, simulate_email(request, outcome: "accepted")
    assert_equal deliveries_before, ActionMailer::Base.deliveries
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_raises(BillingEmailLab::Invalid) { simulate_email(request, outcome: "accepted") }
    assert_raises(BillingEmailLab::Invalid) { register_email }
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
  end

  test "email lab refuses specimens real addresses and unknown or expired eligibility" do
    specimen = context do
      bytes = BillingDocumentPdf.render(document: @invoice).pdf
      BillingDocumentFile.create!(shop: @scenario.fetch(:shop), billing_document: @invoice,
        kind: "specimen_pdf", media_type: "application/pdf", content: bytes,
        byte_size: bytes.bytesize, sha256: Digest::SHA256.hexdigest(bytes))
    end
    assert_raises(BillingEmailLab::Invalid) { register_email(file: specimen) }
    original = context { BillingDocumentFile.find_by!(billing_document: @invoice, kind: "synthetic_original_pdf") }
    assert_raises(BillingEmailLab::Invalid) { register_email(file: original) }
    context { @contact.update!(email_address: "actual@example.com") }
    assert_raises(BillingEmailLab::Invalid) { register_email }
    context { @contact.update!(email_address: "recipient@example.invalid") }
    [ @eligibility.except("issuer_category"), @eligibility.merge("issuer_category" => "large"),
      @eligibility.merge("consent" => false), @eligibility.merge("review_on" => "2026-01-01"),
      @eligibility.merge("review_on" => "2027-09-01") ].each do |value|
      assert_raises(BillingEmailLab::Invalid) { register_email(eligibility: value) }
    end
    travel_to Time.zone.local(2027, 9, 1, 12) do
      @scenario.fetch(:session).update_columns(created_at: Time.current)
      assert_raises(BillingEmailLab::Invalid) { register_email(eligibility: @eligibility.merge("review_on" => "2027-08-31")) }
    end
    assert_equal 0, context { BillingEmailDelivery.count }
  end

  test "email lab holds unknown outcomes and preserves the invoice on simulated failure" do
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    failed = register_email
    assert_equal @payload, simulate_email(failed, outcome: "failed")
    assert_equal "simulated_failed", context { failed.reload.status }
    uncertain = register_email
    assert_equal @payload, simulate_email(uncertain, outcome: "unknown")
    assert_equal "simulated_unknown", context { uncertain.reload.status }
    assert_raises(BillingEmailLab::Invalid) { simulate_email(uncertain, outcome: "accepted") }
    assert_raises(BillingEmailLab::Invalid) { register_email }
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
  end

  test "email lab rechecks permissions contact and deadline without emitting" do
    request = register_email
    context { @contact.update!(archived_at: Time.current) }
    assert_raises(ActiveRecord::RecordNotFound) { simulate_email(request, outcome: "accepted") }
    context { @contact.update!(archived_at: nil, email_address: "changed@example.invalid") }
    assert_raises(BillingEmailLab::Invalid) { simulate_email(request, outcome: "accepted") }
    context { @contact.update!(email_address: "recipient@example.invalid") }
    travel_to Time.zone.local(2027, 6, 1, 12) do
      @scenario.fetch(:session).update_columns(created_at: Time.current)
      assert_raises(BillingEmailLab::Invalid) { simulate_email(request, outcome: "accepted") }
    end
    assert_equal "pending", context { request.reload.status }
    Rails.configuration.x.billing_mail_lab_enabled = false
    assert_raises(BillingEmailLab::Unavailable) { simulate_email(request, outcome: "accepted") }
  end

  test "email lab denies another shop and a revoked shop session" do
    request = register_email
    other = build_scenario
    assert_raises(ActiveRecord::RecordNotFound) do
      context(other) { BillingEmailLab.simulate!(actor: other.fetch(:seller), delivery_id: request.id, outcome: "accepted") }
    end
    context { Session.where(id: Current.session.id).update_all(selected_shop_id: nil, shop_context_version: 2) }
    assert_raises(Pundit::NotAuthorizedError) { simulate_email(request, outcome: "accepted") }
    assert_equal "pending", ActsAsTenant.with_tenant(@scenario.fetch(:shop)) { request.reload.status }
  end

  test "email lab composite foreign keys reject files and contacts from another shop" do
    request = register_email
    other = build_scenario
    other_contact = @contact
    other_invoice = issue(other)
    other_file = context(other) { BillingDocumentFile.find_by!(billing_document: other_invoice, kind: "synthetic_original_pdf") }

    [ { billing_document_file_id: other_file.id }, { billing_document_id: other_invoice.id },
      { professional_contact_id: other_contact.id } ].each do |attributes|
      assert_raises(ActiveRecord::InvalidForeignKey) { context { request.update_columns(attributes) } }
    end
    assert_equal @file.id, context { request.reload.billing_document_file_id }
  end

  test "email lab leaves an interrupted simulation blocked without changing the invoice" do
    request = register_email
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    fail_completion = ->(delivery) do
      raise ActiveRecord::ConnectionTimeoutError, "synthetic interruption" if delivery.status == "simulated_accepted"
    end
    BillingEmailDelivery.set_callback(:update, :before, fail_completion)
    begin
      assert_raises(ActiveRecord::ConnectionTimeoutError) { simulate_email(request, outcome: "accepted") }
    ensure
      BillingEmailDelivery.skip_callback(:update, :before, fail_completion)
    end
    assert_equal "simulating", context { request.reload.status }
    assert_raises(BillingEmailLab::Invalid) { simulate_email(request, outcome: "accepted") }
    assert_raises(BillingEmailLab::Invalid) { register_email }
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
  end

  test "email lab refuses simulation inside an ambient transaction" do
    request = register_email
    context do
      BillingEmailDelivery.transaction do
        assert_raises(BillingEmailLab::AmbientTransaction) do
          BillingEmailLab.simulate!(actor: @scenario.fetch(:seller), delivery_id: request.id, outcome: "accepted")
        end
      end
      assert_equal "pending", request.reload.status
    end
  end

  test "email lab requires every laboratory guard" do
    Rails.configuration.x.billing_enabled = false
    assert_raises(BillingEmailLab::Unavailable) { register_email }
    Rails.configuration.x.billing_enabled = true
    previous = ENV.delete("BILLING_ISOLATED_TEST")
    begin
      assert_raises(BillingEmailLab::Unavailable) { register_email }
    ensure
      ENV["BILLING_ISOLATED_TEST"] = previous
    end
    Rails.configuration.x.billing_mail_lab_enabled = false
    assert_raises(BillingEmailLab::Unavailable) { register_email }
  end
end

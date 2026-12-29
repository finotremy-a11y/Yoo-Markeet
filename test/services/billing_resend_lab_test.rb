require_relative "billing_email_lab_test"
require "base64"
require "openssl"
require "net/http"

class BillingResendLabFixtures < BillingEmailLabFixtures
  @billing_fixture_class = true

  def setup
    super
    @original_file = context { BillingDocumentFile.find_by!(billing_document: @invoice, kind: "synthetic_original_pdf") }
    @provider_id = SecureRandom.uuid
    @secret = "whsec_#{Base64.strict_encode64('synthetic signing key for isolated tests')}"
  end

  def register_original(key: SecureRandom.uuid, file: @original_file)
    grant_test_consent!
    context do
      BillingEmailLab.register_original!(actor: @scenario.fetch(:seller), document_id: @invoice.id, file_id: file.id,
        contact_id: @contact.id, request_key: key, eligibility: @eligibility, recipient_confirmed: true)
    end
  end

  def replace_method(target, name, replacement)
    original = target.method(name)
    target.define_singleton_method(name, replacement)
    yield
  ensure
    target.define_singleton_method(name, original) if original
  end

  def register_historical_original
    request = replace_method(BillingLocalSimulation, :create!, ->(**) { nil }) { register_original }
    assert_nil context { BillingLocalSimulation.find_by(billing_email_delivery: request) }
    request
  end

  def prepared_job(request)
    context do
      authorization_id = BillingExecutionAuthorization.find_by!(billing_email_delivery: request).id
      reservation = BillingEmailEnqueueReservation.find_by(billing_execution_authorization_id: authorization_id)
      if reservation
        BillingEmailEnqueueReservation.where(id: reservation.id, enqueue_reserved_at: nil)
          .update_all(enqueue_reserved_at: Time.current)
      end
      job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id, authorization_id)
      job.job_id = reservation.job_uuid if reservation
      job
    end
  end

  def run_job(request)
    prepared_job(request).perform_now
  end

  def event_payload(request, type:, email_id: @provider_id)
    { type:, created_at: Time.current.iso8601, data: { email_id:, tags: { billing_delivery: request.correlation_id } } }.to_json
  end

  def event_headers(body, event_id: "msg_#{SecureRandom.hex(12)}", timestamp: Time.current.to_i.to_s)
    key = Base64.strict_decode64(@secret.delete_prefix("whsec_"))
    signature = Base64.strict_encode64(OpenSSL::HMAC.digest("SHA256", key, "#{event_id}.#{timestamp}.#{body}"))
    { body:, event_id:, timestamp:, signature: "v1,#{signature}", secret: @secret }
  end

  def receive_event(request, type:, email_id: @provider_id)
    BillingResendEvents.receive!(**event_headers(event_payload(request, type:, email_id:)))
  end
end

class BillingResendLabTest < BillingResendLabFixtures
  test "resend remains disabled while local simulation requires the isolated lab" do
    request = register_original
    assert_not BillingResendTransport.enabled?
    run_job(request)
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
    replace_method(Rails, :env, -> { ActiveSupport::StringInquirer.new("production") }) do
      assert_raises(BillingEmailLab::Unavailable) { run_job(request) }
    end
  end

  test "resend refuses a job inside an ambient transaction" do
    request = register_original
    context do
      BillingEmailDelivery.transaction do
        assert_raises(BillingEmailLab::AmbientTransaction) { run_job(request) }
      end
      assert_equal "pending", request.reload.status
    end
  end

  test "resend persists a solid queue envelope and duplicate execution remains safe" do
    queue_url = ENV["BILLING_ISOLATED_QUEUE_URL"]
    skip "Requires a separate disposable billing queue database" if queue_url.blank?
    raise "Invalid isolated queue URL" unless queue_url.start_with?("postgresql:///isolated_billing_queue?host=/run/postgresql&")

    original_queue_config = SolidQueue::Record.connection_db_config
    SolidQueue::Record.establish_connection(queue_url)
    assert_equal "isolated_billing_queue", SolidQueue::Record.connection.select_value("SELECT current_database()")
    assert_not_equal ApplicationRecord.connection_db_config.database, SolidQueue::Record.connection_db_config.database
    original_adapter = BillingResendDeliveryJob.queue_adapter
    BillingResendDeliveryJob.queue_adapter = :solid_queue
    request = register_original
    calls = 0
    simulated_digests = []
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { calls += 1; simulated_digests << Digest::SHA256.hexdigest(bytes) }) do
        job = context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: request.id) }
        envelope = SolidQueue::Job.find_by!(active_job_id: job.job_id)
        assert_equal "billing_mail", envelope.queue_name
        authorization_id = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request).id }
        arguments = envelope.arguments.fetch("arguments")
        assert_equal 3, arguments.size
        assert arguments.all? { |argument| argument.is_a?(Integer) }, "Queue payload must contain only identifiers"
        assert_equal [ @scenario.fetch(:shop).id, request.id, authorization_id ], arguments
        ActiveJob::Base.execute(envelope.arguments)
        ActiveJob::Base.execute(envelope.arguments)
      end
    end
    assert_equal 1, calls
    assert_equal [ context { @original_file.sha256 } ], simulated_digests
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
  ensure
    BillingResendDeliveryJob.queue_adapter = original_adapter if original_adapter
    SolidQueue::Record.establish_connection(original_queue_config) if original_queue_config
  end

  test "resend callback has an explicit test only webhook decision" do
    key = "POST /billing/resend/events(.:format)"
    audit = AccessRegistry.audit(Rails.application.routes.routes)
    audit.each_value { |issues| assert_not_includes issues, key }
    entry = AccessRegistry.entries.fetch(key)
    assert_equal "webhook", entry.rule
    assert entry.applies_to?("test")
    assert_not entry.applies_to?("production")
  end

  test "resend registers only the archived original and queues a duplicate safe job" do
    assert_raises(BillingEmailLab::Invalid) { register_original(file: @file) }
    assert_raises(BillingEmailLab::Invalid) do
      context do
        BillingEmailLab.register_original!(actor: @scenario.fetch(:seller), document_id: @invoice.id, file_id: @original_file.id,
          contact_id: @contact.id, request_key: SecureRandom.uuid, eligibility: @eligibility, recipient_confirmed: false)
      end
    end
    key = SecureRandom.uuid
    request = register_original(key:)
    assert_equal request.id, register_original(key:).id
    simulated = []
    deliveries = ActionMailer::Base.deliveries.dup
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    transport = ->(bytes:) { simulated << Digest::SHA256.hexdigest(bytes) }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, transport) do
        job = context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: request.id) }
        assert job.successfully_enqueued?
        run_job(request)
        run_job(request)
      end
    end
    assert_equal 1, simulated.size
    assert_equal [ context { @original_file.sha256 } ], simulated
    assert_equal deliveries, ActionMailer::Base.deliveries
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil context { request.reload.resend_email_id }
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
  end

  test "seller confirmation without a verifiable protected consent blocks only the email request" do
    unconsented = context do
      @customer.professional_contacts.create!(shop: @scenario.fetch(:shop), name: "Synthetic unconsented contact",
        email_address: "unconsented@example.invalid", functions: %w[billing])
    end
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    request = context do
      BillingEmailLab.register_original!(actor: @scenario.fetch(:seller), document_id: @invoice.id,
        file_id: @original_file.id, contact_id: unconsented.id, request_key: SecureRandom.uuid,
        eligibility: @eligibility, recipient_confirmed: true)
    end

    assert_equal "blocked", request.status
    assert_nil request.correlation_id
    assert_equal "channel:consent_missing", request.last_error_code
    assert_empty context { BillingExecutionAuthorization.where(billing_email_delivery: request) }
    assert_empty context { BillingLocalSimulation.where(billing_email_delivery: request) }
    evaluation = context { BillingEmailChannelEvaluation.find_by!(billing_email_delivery: request, stage: "request") }
    assert_equal "blocked", evaluation.decision
    assert_equal "consent_missing", evaluation.reason_code
    assert_nil evaluation.billing_email_consent_event_id
    assert_equal Digest::SHA256.hexdigest("unconsented@example.invalid"), evaluation.recipient_digest
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
  end

  test "expired consent and a grant for another document scope block the email request" do
    contact = context do
      @customer.professional_contacts.create!(shop: @scenario.fetch(:shop), name: "Synthetic expired contact",
        email_address: "expired@example.invalid", functions: %w[billing])
    end
    context do
      now = Time.current
      BillingEmailConsentWorkflow.grant!(actor: @scenario.fetch(:seller),
        customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: contact.id,
        scope: "invoice", evidence_reference: "TEST:protected-proof:expired",
        consent_text_version: "TEST:synthetic-v1", evidence_verified_by: @scenario.fetch(:seller),
        consented_at: now - 2.days, validity_kind: "expires", valid_until: now - 1.day,
        request_key: SecureRandom.uuid)
      BillingEmailConsentWorkflow.grant!(actor: @scenario.fetch(:seller),
        customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: contact.id,
        scope: "credit", evidence_reference: "TEST:protected-proof:credit-only",
        consent_text_version: "TEST:synthetic-v1", evidence_verified_by: @scenario.fetch(:seller),
        consented_at: now - 1.minute, validity_kind: "no_expiry", request_key: SecureRandom.uuid)
    end
    request = context do
      BillingEmailLab.register_original!(actor: @scenario.fetch(:seller), document_id: @invoice.id,
        file_id: @original_file.id, contact_id: contact.id, request_key: SecureRandom.uuid,
        eligibility: @eligibility, recipient_confirmed: true)
    end
    evaluation = context { BillingEmailChannelEvaluation.find_by!(billing_email_delivery: request, stage: "request") }

    assert_equal "blocked", evaluation.decision
    assert_equal "consent_expired", evaluation.reason_code
    assert_equal "blocked", request.status
  end

  test "consent is bound to the exact customer and a TEST-only proof reference" do
    unrelated_customer = context { ProfessionalCustomer.create!(name: "Synthetic unrelated customer") }
    unrelated_contact = context do
      unrelated_customer.professional_contacts.create!(shop: @scenario.fetch(:shop), name: "Synthetic unrelated contact",
        email_address: "unrelated@example.invalid", functions: %w[billing])
    end
    assert_raises(ActiveRecord::RecordNotFound) do
      context do
        BillingEmailConsentWorkflow.grant!(actor: @scenario.fetch(:seller),
          customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: unrelated_contact.id,
          scope: "invoice_and_credit", evidence_reference: "TEST:protected-proof:wrong-customer",
          consent_text_version: "TEST:synthetic-v1", evidence_verified_by: @scenario.fetch(:seller),
          consented_at: Time.current, validity_kind: "no_expiry", request_key: SecureRandom.uuid)
      end
    end
    assert_raises(BillingEmailConsentWorkflow::Invalid) do
      context do
        BillingEmailConsentWorkflow.grant!(actor: @scenario.fetch(:seller),
          customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
          scope: "invoice_and_credit", evidence_reference: "protected-store://real-proof",
          consent_text_version: "version-1", evidence_verified_by: @scenario.fetch(:seller),
          consented_at: Time.current, validity_kind: "no_expiry", request_key: SecureRandom.uuid)
      end
    end
    assert_equal 1, context { BillingEmailConsentEvent.where(professional_contact_id: @contact.id).count }
  end

  test "consent records cannot cross shop boundaries" do
    original_scenario = @scenario
    original_contact_id = @contact.id
    other_scenario = build_scenario
    other_contact_id = context(other_scenario) do
      ProfessionalContact.find_by!(shop_id: other_scenario.fetch(:shop).id,
        professional_customer_id: other_scenario.fetch(:draft).professional_customer_id).id
    end
    assert_raises(ActiveRecord::RecordNotFound) do
      context(original_scenario) do
        BillingEmailConsentWorkflow.grant!(actor: original_scenario.fetch(:seller),
          customer_id: original_scenario.fetch(:draft).professional_customer_id, contact_id: other_contact_id,
          scope: "invoice_and_credit", evidence_reference: "TEST:protected-proof:wrong-shop",
          consent_text_version: "TEST:synthetic-v1", evidence_verified_by: original_scenario.fetch(:seller),
          consented_at: Time.current, validity_kind: "no_expiry", request_key: SecureRandom.uuid)
      end
    end
    assert_equal 1, context(original_scenario) {
      BillingEmailConsentEvent.where(professional_contact_id: original_contact_id).count
    }
  end

  test "withdrawal before transport blocks the second evaluation without invoking simulation" do
    request = register_original
    context do
      BillingEmailConsentWorkflow.withdraw!(actor: @scenario.fetch(:seller),
        customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
        recipient_digest: request.recipient_digest, scope: "invoice_and_credit", request_key: SecureRandom.uuid)
    end
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    original_archive = context { [ @original_file.reload.sha256, @original_file.verified_bytes! ] }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "No transport may run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "Blocked email must not be simulated" }) do
        assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
      end
    end

    evaluations = context do
      BillingEmailChannelEvaluation.where(billing_email_delivery: request).to_a
        .sort_by { |evaluation| { "request" => 0, "pre_transport" => 1 }.fetch(evaluation.stage) }
    end
    assert_equal [ [ "request", "allowed", nil ], [ "pre_transport", "blocked", "consent_withdrawn" ] ],
      evaluations.map { |evaluation| [ evaluation.stage, evaluation.decision, evaluation.reason_code ] }
    assert_equal context { BillingEmailConsentEvent.where(professional_contact_id: @contact.id).order(:id).last.id },
      evaluations.last.billing_email_consent_event_id
    assert_equal "blocked", context { request.reload.status }
    assert_equal "channel:consent_withdrawn", context { request.reload.last_error_code }
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    assert_equal original_archive, context { [ @original_file.reload.sha256, @original_file.verified_bytes! ] }
    assert_equal 2, context { BillingEmailConsentEvent.where(professional_contact_id: @contact.id).count }
    assert_raises(ActiveRecord::StatementInvalid) do
      context { evaluations.last.update_columns(reason_code: "TEST:mutated") }
    end
    assert_raises(ActiveRecord::StatementInvalid) { context { evaluations.last.destroy! } }
  end

  test "changed recipient address before transport is recorded and blocked" do
    request = register_original
    context { @contact.update!(email_address: "changed-recipient@example.invalid") }
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "Changed recipient must not be simulated" }) do
      assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
    end

    evaluation = context do
      BillingEmailChannelEvaluation.find_by!(billing_email_delivery: request, stage: "pre_transport")
    end
    assert_equal "blocked", evaluation.decision
    assert_equal "recipient_changed", evaluation.reason_code
    assert_equal request.recipient_digest, evaluation.recipient_digest
    assert_equal "blocked", context { request.reload.status }
  end

  test "concurrent withdrawals serialize and retain append only consent history" do
    grant_test_consent!
    digest = Digest::SHA256.hexdigest(context { @contact.reload.email_address })
    ready = Queue.new
    release = Queue.new
    workers = 2.times.map do
      Thread.new do
        ready << true
        release.pop
        context do
          BillingEmailConsentWorkflow.withdraw!(actor: @scenario.fetch(:seller),
            customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
            recipient_digest: digest, scope: "invoice_and_credit", request_key: SecureRandom.uuid)
        end
      end
    end
    2.times { ready.pop }
    2.times { release << true }
    workers.each { |worker| assert worker.join(5), "concurrent withdrawal did not finish" }
    workers.each(&:value)

    events = context do
      BillingEmailConsentEvent.where(professional_contact_id: @contact.id, recipient_digest: digest)
        .order(:effective_at, :id).to_a
    end
    assert_equal %w[granted withdrawn withdrawn], events.map(&:event_type)
    latest = context do
      BillingEmailConsentEvent.latest_for(shop_id: @scenario.fetch(:shop).id,
        customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
        recipient_digest: digest, document_kind: "invoice")
    end
    assert_equal "withdrawn", latest.event_type
    assert_raises(ActiveRecord::StatementInvalid) { context { events.last.update_columns(evidence_reference: "TEST:mutated") } }
    assert_raises(ActiveRecord::StatementInvalid) { context { events.last.destroy! } }
  ensure
    workers&.each { |worker| worker.join(5) }
  end

  test "consent and channel evaluation stay unavailable when the test gate is closed" do
    request = register_original
    Rails.configuration.x.billing_mail_lab_enabled = false
    assert_raises(BillingEmailConsentWorkflow::Unavailable) do
      context do
        BillingEmailConsentWorkflow.withdraw!(actor: @scenario.fetch(:seller),
          customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
          recipient_digest: request.recipient_digest, scope: "invoice_and_credit", request_key: SecureRandom.uuid)
      end
    end
    assert_raises(BillingEmailConsentWorkflow::Unavailable) do
      context do
        BillingEmailChannelEligibility.evaluate!(delivery: request, stage: "pre_transport",
          actor: @scenario.fetch(:seller), shop: @scenario.fetch(:shop))
      end
    end
    assert_equal 1, context { BillingEmailConsentEvent.where(professional_contact_id: @contact.id).count }
    assert_equal 1, context { BillingEmailChannelEvaluation.where(billing_email_delivery: request).count }
  ensure
    Rails.configuration.x.billing_mail_lab_enabled = @previous_mail_lab
  end

  test "emitter deadline on the boundary blocks email while preserving the invoice" do
    request = nil
    before = context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
    Time.use_zone("Europe/Paris") do
      travel_to Time.zone.local(2027, 9, 1, 0, 0) do
        context { @scenario.fetch(:session).update_columns(created_at: Time.current) }
        request = register_original
      end
    end
    assert_equal "blocked", request.status
    assert_equal "channel:issuer_deadline_reached", request.last_error_code
    evaluation = context { BillingEmailChannelEvaluation.find_by!(billing_email_delivery: request, stage: "request") }
    assert_equal Date.new(2027, 9, 1), evaluation.issuer_deadline_on
    assert_equal before, context { [ @invoice.reload.attributes, @issuer.reload.next_number ] }
  end

  test "resend transport refuses direct calls despite test flags and an enabled override without a socket" do
    message = Object.new
    previous_key = ENV["RESEND_API_KEY"]
    previous_flag = Rails.configuration.x.billing_resend_api_test_enabled
    ENV["RESEND_API_KEY"] = "synthetic-only"
    Rails.configuration.x.billing_resend_api_test_enabled = true
    replace_method(Net::HTTP, :start, ->(*, **) { flunk "HTTP connection must not open" }) do
      replace_method(Net::HTTP, :new, ->(*, **) { flunk "HTTP client must not be constructed" }) do
        assert_not BillingResendTransport.enabled?
        assert_raises(BillingResendTransport::Unavailable) do
          BillingResendTransport.deliver!(message:, correlation_id: SecureRandom.uuid)
        end
        replace_method(BillingResendTransport, :enabled?, -> { true }) do
          assert_raises(BillingResendTransport::Unavailable) do
            BillingResendTransport.deliver!(message:, correlation_id: SecureRandom.uuid)
          end
        end
      end
    end
  ensure
    Rails.configuration.x.billing_resend_api_test_enabled = previous_flag
    previous_key ? ENV["RESEND_API_KEY"] = previous_key : ENV.delete("RESEND_API_KEY")
  end

  test "resend local transport validates bytes without HTTP or mail delivery" do
    bytes = context { @original_file.verified_bytes! }
    before_digest = Digest::SHA256.hexdigest(bytes)
    before_size = bytes.bytesize
    deliveries = ActionMailer::Base.deliveries.dup
    replace_method(Net::HTTP, :start, ->(*, **) { flunk "HTTP connection must not open" }) do
      replace_method(Net::HTTP, :new, ->(*, **) { flunk "HTTP client must not be constructed" }) do
        assert_nil BillingLocalSimulationTransport.perform!(bytes:)
        [ nil, "", 123 ].each do |invalid|
          assert_raises(BillingEmailLab::Invalid) { BillingLocalSimulationTransport.perform!(bytes: invalid) }
        end
      end
    end
    assert_equal before_digest, Digest::SHA256.hexdigest(bytes)
    assert_equal before_size, bytes.bytesize
    assert_equal deliveries, ActionMailer::Base.deliveries
    Rails.configuration.x.billing_mail_lab_enabled = false
    assert_raises(BillingEmailLab::Unavailable) { BillingLocalSimulationTransport.perform!(bytes:) }
  end

  test "resend unexpected local simulation error propagates and is never automatically retried" do
    request = register_original
    calls = 0
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { calls += 1; raise IOError, "synthetic interruption" }) do
        error = assert_raises(IOError) { run_job(request) }
        assert_equal "synthetic interruption", error.message
        run_job(request)
      end
    end
    assert_equal 1, calls
    assert_equal "simulating", context { request.reload.status }
    assert_nil request.resend_email_id
    assert context { request.reconciliation_required? }
    receive_event(request, type: "email.delivered")
    assert_nil context { request.reload.resend_email_id }
    assert_equal "simulating", request.status
    assert context { BillingIncident.open.exists?(billing_email_delivery: request, kind: "delivery_uncertain") }
  end

  test "resend concurrent duplicate jobs invoke the transport only once" do
    request = register_original
    calls = Queue.new
    started = Queue.new
    release = Queue.new
    job = prepared_job(request)
    workers = []
    transport = ->(bytes:) { calls << true; started << true; release.pop }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, transport) do
        workers << Thread.new { BillingResendDeliveryJob.deserialize(job.serialize).perform_now }
        Timeout.timeout(5) { started.pop }
        workers << Thread.new { BillingResendDeliveryJob.deserialize(job.serialize).perform_now }
        release << true
        workers.each { |worker| assert worker.join(5), "duplicate job did not finish" }
        workers.each(&:value)
      end
    end
    assert_equal 1, calls.size
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
  ensure
    release << true if release
    workers&.each { |worker| worker.join(5) }
  end

  test "resend interruption before transport leaves a durable non retryable claim" do
    request = register_original
    calls = 0
    file = @original_file
    replace_method(BillingDocumentFile, :find_by!, ->(**) { file }) do
      replace_method(file, :verified_bytes!, -> { raise IOError, "synthetic interruption" }) do
        assert_raises(IOError) { run_job(request) }
      end
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { calls += 1 }) { run_job(request) }
    end
    assert_equal 0, calls
    assert_equal "simulating", context { request.reload.status }
    receive_event(request, type: "email.sent")
    assert context { request.reconciliation_required? }
  end

  test "resend interruption after transport leaves a durable non retryable claim" do
    request = register_original
    calls = 0
    failure = ->(delivery) { raise IOError, "synthetic commit failure" if delivery.status == "simulated_accepted" }
    BillingEmailDelivery.set_callback(:update, :before, failure)
    begin
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
        replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { calls += 1 }) do
          assert_raises(IOError) { run_job(request) }
          run_job(request)
        end
      end
    ensure
      BillingEmailDelivery.skip_callback(:update, :before, failure)
    end
    assert_equal 1, calls
    assert_equal "simulating", context { request.reload.status }
  end

  test "resend rechecks recipient before transport" do
    request = register_original
    context { @contact.update!(email_address: "changed@example.invalid") }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
        assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
        assert_equal "blocked", context { request.reload.status }
      end
    end
    assert_equal "blocked", ActsAsTenant.with_tenant(@scenario.fetch(:shop)) { request.reload.status }
  end

  test "resend rechecks a revoked session before transport" do
    request = register_original
    Session.where(id: @scenario.fetch(:session).id).update_all(selected_shop_id: nil, shop_context_version: 2)
    replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
      assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
    end
    assert_equal "blocked", ActsAsTenant.with_tenant(@scenario.fetch(:shop)) { request.reload.status }
  end

  test "resend blocks revoked declared eligibility before transport" do
    request = register_original
    context { request.update!(eligibility: @eligibility.merge("consent" => false)) }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
        assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
      end
    end
    assert_equal "blocked", context { request.reload.status }
  end

  test "resend blocks a missing original without regenerating or sending" do
    request = register_original
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingDocumentFile, :find_by!, ->(**) { raise ActiveRecord::RecordNotFound }) do
        replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
          assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
        end
      end
    end
    assert_equal "blocked", context { request.reload.status }
  end

  test "resend blocks an original failing integrity verification" do
    request = register_original
    file = @original_file
    replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
      replace_method(BillingDocumentFile, :find_by!, ->(**) { file }) do
        replace_method(file, :verified_bytes!, -> { raise BillingPgFileLab::IntegrityError }) do
          assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
        end
      end
    end
    assert_equal "blocked", context { request.reload.status }
  end

  test "resend event arriving before local simulation commits waits and records a contradiction by tag" do
    request = register_original
    headers = event_headers(event_payload(request, type: "email.delivered"))
    worker = nil
    waiter = Queue.new
    transport = lambda do |bytes:|
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          waiter << connection.select_value("SELECT pg_backend_pid()")
          BillingResendEvents.receive!(**headers)
        end
      end
      pid = waiter.pop
      connection = ActiveRecord::Base.connection
      Timeout.timeout(5) do
        loop do
          sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT wait_event_type FROM pg_stat_activity WHERE pid = ?", pid ])
          break if connection.uncached { connection.select_value(sql) } == "Lock"

          sleep 0.01
        end
      end
      nil
    end
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, transport) { run_job(request) }
    end
    assert worker.join(5), "webhook did not complete"
    assert_instance_of BillingEmailDeliveryEvent, worker.value
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil context { request.reload.resend_email_id }
    assert_equal [ "email.delivered" ], context { request.billing_email_delivery_events.pluck(:event_type) }
    assert context { BillingIncident.open.exists?(billing_email_delivery: request, kind: "delivery_uncertain") }
  ensure
    worker&.join(5)
  end

  test "resend verifies events deduplicates and retains contradictory unordered observations" do
    request = register_historical_original
    context { request.update!(status: "simulating", attempted_at: Time.current) }
    opened = event_headers(event_payload(request, type: "email.opened"))
    first = BillingResendEvents.receive!(**opened)
    assert_equal first.id, BillingResendEvents.receive!(**opened).id
    assert_raises(BillingResendEvents::InvalidSignature) { BillingResendEvents.receive!(**opened.merge(body: opened[:body] + " ")) }
    assert_raises(BillingResendEvents::InvalidSignature) { BillingResendEvents.receive!(**opened.merge(timestamp: "1")) }
    receive_event(request, type: "email.delivered")
    receive_event(request, type: "email.bounced")
    receive_event(request, type: "email.failed")
    assert context { request.reload.reconciliation_required? }
    assert_equal %w[email.bounced email.delivered email.failed email.opened], context { request.billing_email_delivery_events.order(:event_type).pluck(:event_type) }
    conflicting = event_headers(event_payload(request, type: "email.failed"), event_id: opened[:event_id])
    assert_raises(BillingResendEvents::Conflict) { BillingResendEvents.receive!(**conflicting) }
    assert_raises(BillingResendEvents::Conflict) { receive_event(request, type: "email.sent", email_id: SecureRandom.uuid) }
    refute context { first.update(event_type: "email.sent") }
    refute context { first.destroy }
  end

  test "resend database guards recipient confirmation and cross shop events" do
    request = register_original
    assert_raises(ActiveRecord::StatementInvalid) do
      context { BillingEmailDelivery.where(id: request.id).update_all(recipient_confirmed_at: nil) }
    end
    context { request.update!(status: "simulating", attempted_at: Time.current) }
    event = receive_event(request, type: "email.sent")
    other = build_scenario
    assert_raises(ActiveRecord::InvalidForeignKey) { context { event.update_columns(shop_id: other.fetch(:shop).id) } }
  end

  test "resend webhook route rejects invalid signatures and accepts only verified events" do
    request = register_original
    context { request.update!(status: "simulating", attempted_at: Time.current) }
    body = event_payload(request, type: "email.sent")
    signed = event_headers(body)
    previous_secret = ENV["BILLING_RESEND_WEBHOOK_SECRET"]
    ENV["BILLING_RESEND_WEBHOOK_SECRET"] = @secret
    headers = { "CONTENT_TYPE" => "application/json", "svix-id" => signed[:event_id],
      "svix-timestamp" => signed[:timestamp], "svix-signature" => signed[:signature] }
    client = ActionDispatch::Integration::Session.new(Rails.application)
    client.post("/billing/resend/events", params: body + " ", headers:)
    assert_equal 403, client.response.status
    client.post("/billing/resend/events", params: body, headers:)
    assert_equal 200, client.response.status
    assert_equal [ "email.sent" ], context { request.billing_email_delivery_events.pluck(:event_type) }
  ensure
    previous_secret ? ENV["BILLING_RESEND_WEBHOOK_SECRET"] = previous_secret : ENV.delete("BILLING_RESEND_WEBHOOK_SECRET")
  end

  test "resend validates the published svix signature vector" do
    travel_to Time.at(1_731_705_121).utc do
      assert_nil BillingResendEvents.send(:verify!, body: '{"event_type":"ping","data":{"success":true}}',
        event_id: "msg_loFOjxBNrRLzqYUf", timestamp: "1731705121",
        signature: "v1,rAvfW3dJ/X/qxhsaXPOyyCGmRKsaKWcsNccKXlIktD0=",
        secret: "whsec_plJ3nmyCDGBKInavdOK15jsl")
    end
  end
end

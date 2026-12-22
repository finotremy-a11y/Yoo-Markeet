require_relative "billing_execution_workflow_test"
require "net/http"
require "net/smtp"

class BillingLocalSimulationTest < BillingExecutionWorkflowFixtures
  include ActiveJob::TestHelper

  def build_local_credit
    line = context { @invoice.billing_invoice_lines.first! }
    @credit_document = credit(invoice: @invoice, lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
    @credit_file = context { BillingDocumentFile.find_by!(billing_document: @credit_document, kind: "synthetic_original_pdf") }
  end

  def register_local_credit(key: SecureRandom.uuid, file: @credit_file, contact: @contact, scenario: @scenario)
    grant_test_consent!(scenario:, contact_id: contact.id)
    context(scenario) do
      BillingEmailLab.register_credit_simulation!(actor: scenario.fetch(:seller), document_id: @credit_document.id,
        file_id: file.id, contact_id: contact.id, request_key: key, eligibility: @eligibility, recipient_confirmed: true)
    end
  end

  def enqueue_local(request, scenario: @scenario)
    context(scenario) do
      BillingEmailLab.enqueue_original!(actor: scenario.fetch(:seller), delivery_id: request.id)
    end
  end

  def local_record(request)
    context { BillingLocalSimulation.find_by!(billing_email_delivery_id: request.id) }
  end

  def local_counts
    context { [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingLocalSimulation.count ] }
  end

  def without_external_delivery
    deliveries = ActionMailer::Base.deliveries.dup
    replace_method(Net::HTTP, :start, ->(*, **) { flunk "local simulation must not open an HTTP connection" }) do
      replace_method(Net::HTTP, :new, ->(*, **) { flunk "local simulation must not construct an HTTP client" }) do
        replace_method(Net::SMTP, :start, ->(*, **) { flunk "local simulation must not open an SMTP connection" }) do
          replace_method(Net::SMTP, :new, ->(*, **) { flunk "local simulation must not construct an SMTP client" }) do
            replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "local simulation must not call Resend" }) do
              yield
            end
          end
        end
      end
    end
    assert_equal deliveries, ActionMailer::Base.deliveries
  end

  def capture_local_bytes
    bytes_seen = []
    original = BillingLocalSimulationTransport.method(:perform!)
    without_external_delivery do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) {
        bytes_seen << Digest::SHA256.hexdigest(bytes)
        original.call(bytes:)
      }) { yield }
    end
    bytes_seen
  end

  def legacy_credit_request(correlated: false)
    context do
      attributes = { shop: @scenario.fetch(:shop), billing_document: @credit_document, billing_document_file: @credit_file,
        professional_customer_id: @contact.professional_customer_id, professional_contact: @contact,
        actor: @scenario.fetch(:seller), request_key: SecureRandom.uuid,
        recipient_digest: Digest::SHA256.hexdigest(@contact.email_address), eligibility: @eligibility,
        status: "blocked", attempted_at: Time.current, last_error_code: "revalidation:Synthetic" }
      if correlated
        attributes.merge!(request_session: @scenario.fetch(:session), shop_context_version: 1,
          recipient_confirmed_at: Time.current, correlation_id: SecureRandom.uuid)
      end
      BillingEmailDelivery.create!(**attributes)
    end
  end

  test "local simulation first credit uses its archived piece once without changing accounting or provider identity" do
    build_local_credit
    key = SecureRandom.uuid
    before_counts = local_counts
    request = register_local_credit(key:)
    assert_equal before_counts.map { |count| count + 1 }, local_counts
    assert_equal request.id, register_local_credit(key:).id
    assert_equal before_counts.map { |count| count + 1 }, local_counts
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    simulation = local_record(request)
    assert_equal @scenario.fetch(:shop).id, simulation.shop_id
    assert_equal @credit_document.id, simulation.billing_document_id
    assert_equal authorization.id, simulation.billing_execution_authorization_id
    assert_nil authorization.predecessor_delivery_id
    assert_equal @credit_file.id, request.billing_document_file_id
    assert_equal @invoice.id, context { request.billing_document.original_invoice_id }
    before = context { [ @invoice.reload.attributes, @credit_document.reload.attributes, @issuer.reload.next_number ] }
    bytes = context { @credit_file.verified_bytes! }
    assert_not_equal context { Digest::SHA256.hexdigest(@original_file.verified_bytes!) }, Digest::SHA256.hexdigest(bytes)
    seen = capture_local_bytes do
      run_job(request)
      run_job(request)
    end
    assert_equal [ Digest::SHA256.hexdigest(bytes) ], seen
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
    assert_empty context { request.billing_email_delivery_events.to_a }
    assert_equal before, context { [ @invoice.reload.attributes, @credit_document.reload.attributes, @issuer.reload.next_number ] }
  end

  test "local simulation invoice worker also uses only archived bytes in memory" do
    request = register_original
    simulation = local_record(request)
    before = context { simulation.reload.attributes }
    seen = capture_local_bytes { run_job(request) }
    assert_equal [ context { Digest::SHA256.hexdigest(@original_file.verified_bytes!) } ], seen
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
    assert_equal before, context { simulation.reload.attributes }
  end

  test "local simulation does not write archived bytes into application job or database logs" do
    build_local_credit
    request = register_local_credit
    bytes = context { @credit_file.verified_bytes! }
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    previous = [ Rails.logger, ActiveRecord::Base.logger, ActiveJob::Base.logger ]
    Rails.logger = ActiveRecord::Base.logger = ActiveJob::Base.logger = logger
    without_external_delivery { run_job(request) }
    assert_includes output.string, "BillingResendDeliveryJob"
    refute output.string.b.include?(bytes.b), "Archived PDF must not appear in logs"
    refute output.string.include?(Base64.strict_encode64(bytes)), "Encoded PDF must not appear in logs"
  ensure
    Rails.logger, ActiveRecord::Base.logger, ActiveJob::Base.logger = previous if previous
  end

  test "local simulation duplicate credit jobs execute only once concurrently" do
    build_local_credit
    request = register_local_credit
    calls = Queue.new
    started = Queue.new
    release = Queue.new
    workers = []
    without_external_delivery do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { calls << true; started << true; release.pop }) do
        workers << Thread.new { ActiveRecord::Base.connection_pool.with_connection { run_job(request) } }
        Timeout.timeout(10) { started.pop }
        workers << Thread.new { ActiveRecord::Base.connection_pool.with_connection { run_job(request) } }
        release << true
        Timeout.timeout(15) { workers.each(&:value) }
      end
    end
    assert_equal 1, calls.size
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
  ensure
    release << true if release
    workers&.each { |worker| worker.join(2) }
  end

  test "local simulation credit retry stops on contradiction after claim" do
    build_local_credit
    @delivery = register_local_credit
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    request = register_retry
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id, authorization.id)
    claimed = Queue.new
    release = Queue.new
    original = job.method(:claim)
    job.define_singleton_method(:claim) do |shop, delivery_id, authorization_id|
      result = original.call(shop, delivery_id, authorization_id)
      claimed << true
      release.pop
      result
    end
    worker = nil
    without_external_delivery do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "contradiction must block simulation" }) do
        worker = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            assert_raises(BillingResendDeliveryJob::Blocked) { job.perform_now }
          end
        end
        Timeout.timeout(10) { claimed.pop }
        receive_event(@delivery, type: "email.sent")
        release << true
        Timeout.timeout(15) { worker.value }
      end
    end
    assert_equal "blocked", context { request.reload.status }
    assert_nil request.resend_email_id
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  ensure
    release << true if release && worker&.alive?
    worker&.join(2)
  end

  test "local simulation first credit persists a SolidQueue envelope containing only identifiers" do
    build_local_credit
    request = register_local_credit
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    queue_url = ENV["BILLING_ISOLATED_QUEUE_URL"]
    skip "Requires a separate disposable billing queue database" if queue_url.blank?
    raise "Invalid isolated queue URL" unless queue_url.start_with?("postgresql:///isolated_billing_queue?host=/run/postgresql&")

    original_queue_config = SolidQueue::Record.connection_db_config
    SolidQueue::Record.establish_connection(queue_url)
    assert_equal "isolated_billing_queue", SolidQueue::Record.connection.select_value("SELECT current_database()")
    assert_not_equal ApplicationRecord.connection_db_config.database, SolidQueue::Record.connection_db_config.database
    previous_adapter = BillingResendDeliveryJob.queue_adapter
    BillingResendDeliveryJob.queue_adapter = :solid_queue
    seen = capture_local_bytes do
      job = enqueue_local(request)
      assert job.successfully_enqueued?
      envelope = SolidQueue::Job.find_by!(active_job_id: job.job_id)
      assert_equal "billing_mail", envelope.queue_name
      assert_equal [ @scenario.fetch(:shop).id, request.id, authorization.id ], envelope.arguments.fetch("arguments")
      assert envelope.arguments.fetch("arguments").all? { |argument| argument.is_a?(Integer) }
      serialized = envelope.arguments.to_json
      assert_not_includes serialized, @contact.email_address
      assert_not_includes serialized, @eligibility.fetch("evidence")
      refute serialized.include?(Base64.strict_encode64(context { @credit_file.verified_bytes! })), "PDF must not appear in the queue"
      ActiveJob::Base.execute(envelope.arguments)
      ActiveJob::Base.execute(envelope.arguments)
    end
    assert_equal [ context { Digest::SHA256.hexdigest(@credit_file.verified_bytes!) } ], seen
    assert_nil context { request.reload.resend_email_id }
  ensure
    BillingResendDeliveryJob.queue_adapter = previous_adapter if previous_adapter
    SolidQueue::Record.establish_connection(original_queue_config) if original_queue_config
  end

  test "local simulation initial registration rolls back delivery and authorization when registry fails" do
    build_local_credit
    [ -> { register_original }, -> { register_local_credit } ].each do |register|
      before = local_counts
      replace_method(BillingLocalSimulation, :create!, ->(**) { raise IOError, "synthetic registry failure" }) do
        assert_raises(IOError) { register.call }
      end
      assert_equal before, local_counts
    end
  end

  test "local simulation credit retry records its own authorization atomically and remains idempotent" do
    build_local_credit
    @delivery = register_local_credit
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    before = local_counts
    predecessor = context { @delivery.reload.attributes }
    replace_method(BillingLocalSimulation, :create!, ->(**) { raise IOError, "synthetic retry registry failure" }) do
      assert_raises(IOError) { register_retry }
    end
    assert_equal before, local_counts
    key = SecureRandom.uuid
    request = register_retry(key:)
    assert_equal request.id, register_retry(key:).id
    assert_equal before.map { |count| count + 1 }, local_counts
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    assert_equal @delivery.id, authorization.predecessor_delivery_id
    assert_equal authorization.id, local_record(request).billing_execution_authorization_id
    assert_not_equal local_record(@delivery).id, local_record(request).id
    assert_equal [ context { Digest::SHA256.hexdigest(@credit_file.verified_bytes!) } ], capture_local_bytes { run_job(request) }
    assert_equal predecessor, context { @delivery.reload.attributes }
    assert_nil context { request.reload.resend_email_id }
  end

  test "local simulation registry is unique immutable and rejects mismatched document authorization and shop" do
    build_local_credit
    request = register_local_credit
    simulation = local_record(request)
    before = context { simulation.reload.attributes }
    attributes = before.except("id")
    assert_raises(ActiveRecord::RecordNotUnique) do
      context { BillingLocalSimulation.insert_all!([ attributes ]) }
    end
    candidates = context do
      2.times.map do
        candidate = BillingEmailDelivery.create!(request.attributes.except("id").merge(
          "request_key" => SecureRandom.uuid, "correlation_id" => SecureRandom.uuid))
        authorization = BillingExecutionAuthorization.create!(shop: @scenario.fetch(:shop),
          billing_document: @credit_document, billing_email_delivery: candidate)
        [ candidate, authorization ]
      end
    end
    candidate, authorization = candidates.first
    candidate_attributes = attributes.merge("billing_email_delivery_id" => candidate.id,
      "billing_execution_authorization_id" => authorization.id)
    [ { "billing_email_delivery_id" => candidates.last.first.id },
      { "billing_execution_authorization_id" => candidates.last.last.id },
      { "billing_document_id" => @invoice.id } ].each do |mismatch|
      assert_raises(ActiveRecord::InvalidForeignKey) do
        context { BillingLocalSimulation.insert_all!([ candidate_attributes.merge(mismatch) ]) }
      end
    end
    other = build_scenario(two_notes: false)
    assert_raises(ActiveRecord::InvalidForeignKey) do
      ActsAsTenant.without_tenant do
        BillingLocalSimulation.insert_all!([ candidate_attributes.merge("shop_id" => other.fetch(:shop).id) ])
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      context { BillingLocalSimulation.where(id: simulation.id).update_all(created_at: simulation.created_at + 1.second) }
    end
    assert_raises(ActiveRecord::StatementInvalid) { context { simulation.delete } }
    assert_equal before, context { simulation.reload.attributes }
  end

  test "local simulation credit registration and enqueue deny staff and another shop" do
    build_local_credit
    staff = User.create!(email_address: "local-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context { ShopStaffMembership.create!(user: staff, accepted_at: Time.current) }
    staff_scenario = @scenario.merge(seller: staff, session:)
    before = local_counts
    assert_raises(Pundit::NotAuthorizedError) { register_local_credit(scenario: staff_scenario) }
    assert_equal before, local_counts
    request = register_local_credit
    original_contact = @contact
    other = build_scenario(two_notes: false)
    @contact = original_contact
    assert_raises(ActiveRecord::RecordNotFound) { register_local_credit(scenario: other) }
    without_external_delivery do
      replace_method(BillingResendDeliveryJob, :perform_later, ->(*) { flunk "unauthorized request must not be queued" }) do
        assert_raises(Pundit::NotAuthorizedError) { enqueue_local(request, scenario: staff_scenario) }
        assert_raises(ActiveRecord::RecordNotFound) { enqueue_local(request, scenario: other) }
      end
      authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
      assert_raises(ActiveRecord::RecordNotFound) do
        BillingResendDeliveryJob.perform_now(other.fetch(:shop).id, request.id, authorization.id)
      end
    end
    assert_empty context(other) { BillingLocalSimulation.where(billing_email_delivery_id: request.id).to_a }
    assert_equal "pending", context { request.reload.status }
  end

  test "local simulation credit rejects invoice piece and third party contact before registration" do
    build_local_credit
    other_contact = context do
      customer = ProfessionalCustomer.create!(name: "Other synthetic customer", payment_terms: "Synthetic terms")
      customer.professional_contacts.create!(shop: @scenario.fetch(:shop), name: "Other synthetic contact",
        email_address: "other@example.invalid", functions: %w[billing])
    end
    before = local_counts
    assert_raises(ActiveRecord::RecordNotFound) { register_local_credit(file: @original_file) }
    assert_raises(ActiveRecord::RecordNotFound) { register_local_credit(contact: other_contact) }
    assert_equal before, local_counts
  end

  test "local simulation first credit worker rechecks original invoice customer binding" do
    build_local_credit
    request = register_local_credit
    other_contact = context do
      customer = ProfessionalCustomer.create!(name: "Different synthetic customer", payment_terms: "Synthetic terms")
      customer.professional_contacts.create!(shop: @scenario.fetch(:shop), name: "Different synthetic contact",
        email_address: "different@example.invalid", functions: %w[billing])
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      context do
        request.update!(professional_customer_id: other_contact.professional_customer_id,
          professional_contact_id: other_contact.id, recipient_digest: Digest::SHA256.hexdigest(other_contact.email_address))
      end
    end
    without_external_delivery do
      replace_method(BillingEmailLab, :credit_customer_id!, ->(**) { other_contact.professional_customer_id }) do
        replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "customer mismatch must block simulation" }) do
          assert_raises(BillingEmailLab::Invalid, BillingResendDeliveryJob::Blocked) { run_job(request) }
        end
      end
    end
    assert_nil context { request.reload.resend_email_id }
    assert_not_equal "simulated_accepted", request.status
  end

  test "local simulation first credit enqueue and worker reject incomplete earlier history" do
    build_local_credit
    request = register_local_credit
    legacy = legacy_credit_request
    before = context { legacy.reload.attributes }
    without_external_delivery do
      replace_method(BillingResendDeliveryJob, :perform_later, ->(*) { flunk "incomplete history must not be queued" }) do
        assert_raises(BillingEmailLab::Invalid) { enqueue_local(request) }
      end
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "incomplete history must not be simulated" }) do
        assert_raises(BillingEmailLab::Invalid, BillingResendDeliveryJob::Blocked) { run_job(request) }
      end
    end
    assert_equal before, context { legacy.reload.attributes }
    assert_nil context { request.reload.resend_email_id }
    assert_not_equal "simulated_accepted", request.status
  end

  test "local simulation does not reuse an initial credit with an eligibility incident" do
    build_local_credit
    request = register_local_credit
    context { BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: request) }
    without_external_delivery do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "incident must block simulation" }) do
        assert_raises(BillingEmailLab::Invalid) { enqueue_local(request) }
        assert_raises(BillingResendDeliveryJob::EligibilityBlocked) { run_job(request) }
      end
    end
    assert_equal "blocked", context { request.reload.status }
    assert_nil context { request.reload.attempted_at }
    assert_nil request.resend_email_id
  end

  test "local simulation refuses a provider identity already attached to an initial credit" do
    build_local_credit
    request = register_local_credit
    context { request.update!(resend_email_id: SecureRandom.uuid) }
    without_external_delivery do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "provider identity must block simulation" }) do
        assert_raises(BillingEmailLab::Invalid) { enqueue_local(request) }
        assert_raises(BillingEmailLab::Invalid) { run_job(request) }
      end
    end
    assert_equal "pending", context { request.reload.status }
  end

  test "local simulation cannot register a first credit over legacy history without manufacturing a registry" do
    build_local_credit
    legacy = legacy_credit_request
    before = context { legacy.reload.attributes }
    counts = local_counts
    assert_raises(BillingEmailLab::Invalid) { register_local_credit }
    assert_equal counts, local_counts
    assert_equal before, context { legacy.reload.attributes }
    assert_nil context { BillingLocalSimulation.find_by(billing_email_delivery_id: legacy.id) }
  end

  test "local simulation old authorized job without registry is blocked by enqueue and worker" do
    build_local_credit
    request = legacy_credit_request(correlated: true)
    authorization = context do
      request.update!(status: "pending")
      BillingExecutionAuthorization.create!(shop: @scenario.fetch(:shop), billing_document: @credit_document,
        billing_email_delivery: request)
    end
    counts = local_counts
    without_external_delivery do
      replace_method(BillingResendDeliveryJob, :perform_later, ->(*) { flunk "legacy job must not be queued" }) do
        assert_raises(BillingEmailLab::Invalid) { enqueue_local(request) }
      end
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "legacy job must not be simulated" }) do
        assert_raises(BillingEmailLab::Invalid, BillingResendDeliveryJob::Blocked) do
          BillingResendDeliveryJob.perform_now(@scenario.fetch(:shop).id, request.id, authorization.id)
        end
        assert_raises(BillingEmailLab::Invalid, BillingResendDeliveryJob::Blocked) do
          BillingResendDeliveryJob.perform_now(@scenario.fetch(:shop).id, request.id)
        end
      end
    end
    assert_equal counts, local_counts
    assert_nil context { request.reload.resend_email_id }
    assert_not_equal "simulated_accepted", request.status
  end

  test "local simulation enqueue revalidates recipient and worker verifies archived credit integrity" do
    build_local_credit
    request = register_local_credit
    context { @contact.update!(archived_at: Time.current) }
    without_external_delivery do
      replace_method(BillingResendDeliveryJob, :perform_later, ->(*) { flunk "archived recipient must not be queued" }) do
        assert_raises(BillingEmailLab::Invalid, ActiveRecord::RecordNotFound) { enqueue_local(request) }
      end
    end
    context { @contact.update!(archived_at: nil) }
    file = @credit_file
    without_external_delivery do
      replace_method(BillingDocumentFile, :find_by!, ->(**) { file }) do
        replace_method(file, :verified_bytes!, -> { raise BillingPgFileLab::IntegrityError }) do
          replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "corrupt piece must not be simulated" }) do
            assert_raises(BillingResendDeliveryJob::Blocked, BillingPgFileLab::IntegrityError) { run_job(request) }
          end
        end
      end
    end
    assert_not_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
  end

  test "local simulation guards are checked again by enqueue and worker" do
    build_local_credit
    request = register_local_credit
    Rails.configuration.x.billing_mail_lab_enabled = false
    without_external_delivery do
      assert_raises(BillingEmailLab::Unavailable) { enqueue_local(request) }
      assert_raises(BillingEmailLab::Unavailable) { run_job(request) }
    end
    Rails.configuration.x.billing_mail_lab_enabled = true
    replace_method(Rails, :env, -> { ActiveSupport::StringInquirer.new("production") }) do
      without_external_delivery do
        assert_raises(BillingEmailLab::Unavailable) { enqueue_local(request) }
        assert_raises(BillingEmailLab::Unavailable) { run_job(request) }
      end
    end
    assert_equal "pending", context { request.reload.status }
  end

  test "local simulation Resend direct call always refuses even with API flag key and enabled override" do
    message = Object.new
    previous_flag = Rails.configuration.x.billing_resend_api_test_enabled
    previous_key = ENV["RESEND_API_KEY"]
    Rails.configuration.x.billing_resend_api_test_enabled = true
    ENV["RESEND_API_KEY"] = "synthetic-only-never-a-real-key"
    replace_method(Net::HTTP, :start, ->(*, **) { flunk "direct Resend call must not open a connection" }) do
      replace_method(Net::HTTP, :new, ->(*, **) { flunk "direct Resend call must not construct a client" }) do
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

  test "local simulation cannot enqueue or deliver a synthetic PDF through the old mailer" do
    bytes = context { @original_file.verified_bytes! }
    without_external_delivery do
      assert_no_enqueued_jobs do
        assert_raises(NoMethodError) do
          BillingMailer.with(recipient: "recipient@example.invalid", bytes:).synthetic_original.deliver_later
        end
        assert_raises(NoMethodError) do
          BillingMailer.with(recipient: "recipient@example.invalid", bytes:).synthetic_original.deliver_now
        end
      end
    end
  end

  test "local simulation late signed provider event is recorded once but cannot resolve accepted or not sent" do
    build_local_credit
    @delivery = register_local_credit
    capture_local_bytes { run_job(@delivery) }
    before = local_record(@delivery).attributes
    headers = event_headers(event_payload(@delivery, type: "email.sent"))
    event = nil
    without_external_delivery do
      event = BillingResendEvents.receive!(**headers)
      assert_equal event.id, BillingResendEvents.receive!(**headers).id
    end
    assert_equal @provider_id, event.provider_email_id
    assert_equal 1, context { @delivery.billing_email_delivery_events.count }
    assert_nil context { @delivery.reload.resend_email_id }
    assert_equal "simulated_accepted", @delivery.status
    observation = context { BillingDeliveryObservation.find_by!(billing_email_delivery_id: @delivery.id,
      source_key: "provider_event:#{event.id}") }
    assert_equal "delivery_uncertain", observation.kind
    alert = incident("delivery_uncertain")
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: alert.id).count
    %w[accepted not_sent].each do |outcome|
      assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome:, event:) }
    end
    assert_nil context { alert.reload.resolved_at }
    assert_empty context { BillingDeliveryReconciliation.where(billing_email_delivery_id: @delivery.id).to_a }
    assert_equal before, local_record(@delivery).attributes
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = jar[:session_id]
    client.get(Rails.application.routes.url_helpers.personal_notifications_path)
    assert_equal 200, client.response.status
    text = Nokogiri::HTML(client.response.body).text
    assert_includes text, I18n.t("personal_notifications.billing_delivery_status.local_simulated_accepted")
    assert_includes text, "Événement prestataire inattendu à vérifier"
    client.get(Rails.application.routes.url_helpers.new_seller_billing_incident_delivery_reconciliation_path(alert))
    assert_equal 200, client.response.status
    text = Nokogiri::HTML(client.response.body).text
    assert_includes text, I18n.t("personal_notifications.billing_delivery_status.local_simulated_accepted")
    assert_includes text, "Événement prestataire inattendu à vérifier"
  end
end

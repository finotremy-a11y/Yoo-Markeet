require_relative "billing_delivery_reconciliation_workflow_test"

class BillingExecutionWorkflowFixtures < BillingDeliveryReconciliationWorkflowFixtures
  @billing_fixture_class = true

  def setup
    super
    @delivery = register_original if name.start_with?("test_execution_barrier_")
  end

  def register_retry(key: SecureRandom.uuid, eligibility: @eligibility, scenario: @scenario)
    grant_test_consent!(scenario:)
    context(scenario) do
      BillingExecutionWorkflow.register_retry!(actor: scenario.fetch(:seller), predecessor_id: @delivery.id,
        request_key: key, eligibility:, recipient_confirmed: true,
        recipient_digest: Digest::SHA256.hexdigest(@contact.reload.email_address))
    end
  end

  def reconciled_predecessor
    failure = block_before_transport
    decision = reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    decision
  end

  def start_eligibility_cycle(failure)
    context do
      BillingRetryEligibility.start_cycle!(actor: @scenario.fetch(:seller), incident_id: failure.id)
    end
  end

  def submit_eligibility_review(incident, declaration: @eligibility, digest: Digest::SHA256.hexdigest(@contact.email_address))
    context do
      BillingEligibilityReviewSubmission.submit!(actor: @scenario.fetch(:seller), incident_id: incident.id,
        request_key: SecureRandom.uuid, declaration:, recipient_digest: digest)
    end
  end

  def decide_eligibility(incident, review, expires: nil)
    today = Time.current.in_time_zone("Paris").to_date
    context do
      BillingEligibilityDecisionWorkflow.decide!(actor: @scenario.fetch(:seller), incident_id: incident.id,
        review_id: review.id, request_key: SecureRandom.uuid, outcome: "approved", evidence_obtained_on: today.iso8601,
        accounting_evidence_reference: "SYNTHETIC ACCOUNTANT CONFIRMATION", accounting_confirmed_on: today.iso8601,
        evidence_expires_on: expires&.iso8601, attested: true, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address))
    end
  end

  def approve_unattempted_delivery
    @delivery = register_original
    today = Time.current.in_time_zone("Paris").to_date
    incident = context do
      @delivery.update_columns(eligibility: @eligibility.merge("review_on" => (today - 1).iso8601))
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: @delivery)
    end
    assert_raises(BillingResendDeliveryJob::EligibilityBlocked) { run_job(@delivery) }
    decision = decide_eligibility(incident, submit_eligibility_review(incident))
    [ incident, decision ]
  end
end

class BillingExecutionWorkflowTest < BillingExecutionWorkflowFixtures
  test "unattempted barrier prevents legacy status and attempt resets" do
    @delivery = register_original
    assert_raises(ActiveRecord::StatementInvalid) { context { @delivery.update_columns(status: "simulating") } }
    run_job(@delivery)
    assert_equal "simulated_accepted", context { @delivery.reload.status }
    assert_raises(ActiveRecord::StatementInvalid) { context { @delivery.update_columns(status: "pending") } }
    assert_raises(ActiveRecord::StatementInvalid) { context { @delivery.update_columns(attempted_at: nil) } }
  end

  test "unattempted barrier prevents reactivating the blocked predecessor" do
    approve_unattempted_delivery
    assert_raises(ActiveRecord::StatementInvalid) do
      context { @delivery.update_columns(status: "pending", last_error_code: nil) }
    end
    assert_equal "blocked", context { @delivery.reload.status }
    assert_nil context { @delivery.reload.attempted_at }
  end

  test "unattempted successor is refused before an eligibility decision" do
    @delivery = register_original
    today = Time.current.in_time_zone("Paris").to_date
    incident = context do
      @delivery.update_columns(eligibility: @eligibility.merge("review_on" => (today - 1).iso8601))
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: @delivery)
    end
    assert_raises(BillingResendDeliveryJob::EligibilityBlocked) { run_job(@delivery) }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    assert_empty context { BillingExecutionAuthorization.where(predecessor_delivery: @delivery).to_a }
    assert_nil context { incident.reload.resolved_at }
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "unattempted successor is refused if the isolated network guard is not met" do
    approve_unattempted_delivery
    active_interface = Struct.new(:flags).new(Socket::IFF_UP)
    replace_method(Socket, :getifaddrs, -> { [ active_interface ] }) do
      assert_raises(BillingEmailLab::Invalid) { register_retry }
    end
    assert_empty context { BillingExecutionAuthorization.where(predecessor_delivery: @delivery).to_a }
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "unattempted successor is distinct and old jobs cannot act on it" do
    _incident, decision = approve_unattempted_delivery
    old_attributes = context { @delivery.reload.attributes }
    old_authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: @delivery) }
    key = SecureRandom.uuid
    request = register_retry(key:)
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    assert_equal request.id, register_retry(key:).id
    assert_equal @delivery.id, authorization.predecessor_delivery_id
    assert_not_equal @delivery.correlation_id, request.correlation_id
    assert_empty context { authorization.billing_execution_evidences.to_a }
    assert_equal [ decision.id ], context { authorization.billing_execution_eligibility_evidences.pluck(:billing_eligibility_decision_id) }
    assert_empty context { BillingDeliveryReconciliation.where(billing_email_delivery: @delivery).to_a }

    calls = 0
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "real transport must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { calls += 1 }) do
        run_job(@delivery)
        BillingResendDeliveryJob.perform_now(@scenario.fetch(:shop).id, @delivery.id, authorization.id)
        assert_raises(BillingEmailLab::Invalid) { simulate_email(@delivery, outcome: "accepted") }
        assert_raises(BillingEmailLab::Invalid) do
          BillingResendDeliveryJob.perform_now(@scenario.fetch(:shop).id, request.id, old_authorization.id)
        end
        assert_equal 0, calls
        assert_equal "pending", context { request.reload.status }
        run_job(request)
        assert_equal 1, calls
      end
    end
    assert_equal old_attributes, context { @delivery.reload.attributes }
    assert_equal "simulated_accepted", context { request.reload.status }
  end

  test "concurrent unattempted successors with different keys create exactly one authorization" do
    approve_unattempted_delivery
    start = Queue.new
    keys = 2.times.map { SecureRandom.uuid }
    threads = keys.map do |key|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            [ key, register_retry(key:) ]
          rescue BillingEmailLab::Invalid
            [ key, :rejected ]
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { threads.map(&:value) }
    assert_equal 1, results.count { |_key, result| result == :rejected }
    key, request = results.find { |_key, result| result.is_a?(BillingEmailDelivery) }
    assert_equal request.id, register_retry(key:).id
    assert_equal 1, context { BillingExecutionAuthorization.where(predecessor_delivery: @delivery).count }
    assert_equal 2, context { BillingEmailDelivery.where(billing_document: @invoice).where.not(correlation_id: nil).count }
    assert_empty context { BillingDeliveryReconciliation.where(billing_email_delivery: @delivery).to_a }
    assert_equal "blocked", context { @delivery.reload.status }
    assert_nil context { @delivery.reload.attempted_at }
  ensure
    threads&.each { |thread| thread.join(2) }
  end

  test "unattempted successor rejects a historical block without creation proof" do
    today = Time.current.in_time_zone("Paris").to_date
    @delivery = context do
      BillingEmailDelivery.create!(shop: @scenario.fetch(:shop), billing_document: @invoice,
        billing_document_file: @original_file, professional_customer_id: @scenario.fetch(:draft).professional_customer_id,
        professional_contact: @contact, actor: @scenario.fetch(:seller), request_session: Current.session,
        shop_context_version: Current.session.shop_context_version, recipient_confirmed_at: Time.current,
        request_key: SecureRandom.uuid, correlation_id: SecureRandom.uuid,
        recipient_digest: Digest::SHA256.hexdigest(@contact.email_address),
        eligibility: @eligibility.merge("review_on" => (today - 1).iso8601), status: "blocked",
        last_error_code: BillingEmailDelivery::ELIGIBILITY_REVIEW_BLOCKED)
    end
    incident = context { BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: @delivery) }
    decide_eligibility(incident, submit_eligibility_review(incident))
    before = context { @delivery.reload.attributes }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    assert_equal before, context { @delivery.reload.attributes }
    assert_empty context { BillingDeliveryBarrierEvent.where(billing_email_delivery: @delivery).to_a }
    assert_empty context { BillingExecutionAuthorization.where(predecessor_delivery: @delivery).to_a }
  end

  test "unattempted successor stops when a late provider observation contradicts the proof" do
    approve_unattempted_delivery
    request = register_retry
    receive_event(@delivery, type: "email.sent")
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "simulation must not run" }) do
      assert_raises(BillingEmailLab::Invalid) { run_job(request) }
    end
    assert_equal "pending", context { request.reload.status }
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  end

  test "unattempted successor rechecks consent before simulation" do
    approve_unattempted_delivery
    request = register_retry
    context do
      BillingEmailConsentWorkflow.withdraw!(actor: @scenario.fetch(:seller),
        customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
        recipient_digest: request.recipient_digest, scope: "invoice_and_credit", request_key: SecureRandom.uuid)
    end
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "simulation must not run" }) do
      assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
    end
    assert_equal "blocked", context { request.reload.status }
    assert_equal "channel:consent_withdrawn", context { request.reload.last_error_code }
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "unattempted successor blocks if SQL guard verification fails after claim" do
    approve_unattempted_delivery
    request = register_retry
    original = BillingDeliveryBarrier.method(:require_guards!)
    calls = 0
    replacement = lambda do |**options|
      calls += 1
      raise BillingDeliveryBarrier::Invalid, "synthetic missing guard" if calls > 1

      original.call(**options)
    end
    replace_method(BillingDeliveryBarrier, :require_guards!, replacement) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "simulation must not run" }) do
        assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
      end
    end
    assert_equal 2, calls
    assert_equal "blocked", context { request.reload.status }
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "unattempted successor refuses a disabled database guard" do
    skip "Requires the isolated runner admin trigger option" unless ENV["BILLING_TEST_ADMIN_URL"].present?

    approve_unattempted_delivery
    request = register_retry
    admin = PG.connect(ENV.fetch("BILLING_TEST_ADMIN_URL"))
    disabled = false
    begin
      assert_equal "t", admin.exec(<<~SQL).getvalue(0, 0)
        SELECT current_database() = 'isolated_billing_test'
          AND pg_catalog.current_setting('listen_addresses') = ''
          AND pg_catalog.inet_server_addr() IS NULL
      SQL
      admin.exec("ALTER TABLE public.billing_email_deliveries DISABLE TRIGGER billing_email_delivery_barrier_events")
      disabled = true
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "simulation must not run" }) do
        assert_raises(BillingEmailLab::Invalid) { run_job(request) }
      end
    ensure
      begin
        if disabled && !admin.finished?
          admin.exec("ALTER TABLE public.billing_email_deliveries ENABLE ALWAYS TRIGGER billing_email_delivery_barrier_events")
        end
      ensure
        admin.finish unless admin.finished?
      end
    end
    assert_equal "pending", context { request.reload.status }
    assert_equal "blocked", context { @delivery.reload.status }
    assert_nil context { @delivery.reload.attempted_at }
  end

  test "unattempted successor requires the latest approved recipient declaration" do
    incident, = approve_unattempted_delivery
    assert_raises(BillingEmailLab::Invalid) { register_retry(eligibility: @eligibility.merge("evidence" => "different")) }
    context { @contact.update!(email_address: "different@example.invalid") }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    assert_equal "eligibility_review_approved", context { incident.reload.resolution_reason }
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "unattempted successor rolls back if linking the eligibility decision fails" do
    approve_unattempted_delivery
    before = context do
      [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingDeliveryBarrierEvent.count ]
    end
    replace_method(BillingExecutionEligibilityEvidence, :create!, ->(**) { raise IOError, "synthetic link failure" }) do
      assert_raises(IOError) { register_retry }
    end
    assert_equal before, context {
      [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingDeliveryBarrierEvent.count ]
    }
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "unattempted successor rejects another shop" do
    approve_unattempted_delivery
    other = build_scenario(two_notes: false)
    assert_raises(ActiveRecord::RecordNotFound) do
      context(other) do
        BillingExecutionWorkflow.register_retry!(actor: other.fetch(:seller), predecessor_id: @delivery.id,
          request_key: SecureRandom.uuid, eligibility: @eligibility, recipient_confirmed: true,
          recipient_digest: @delivery.recipient_digest)
      end
    end
    assert_empty context { BillingExecutionAuthorization.where(predecessor_delivery: @delivery).to_a }
  end

  test "unattempted successor stops after claim if a contradiction arrives before simulation" do
    approve_unattempted_delivery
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
    sender = nil
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "simulation must not run" }) do
      sender = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          assert_raises(BillingResendDeliveryJob::Blocked) { job.perform_now }
        end
      end
      Timeout.timeout(10) { claimed.pop }
      receive_event(@delivery, type: "email.sent")
      release << true
      Timeout.timeout(15) { sender.value }
    end
    assert_equal "blocked", context { request.reload.status }
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  ensure
    release << true if release && sender&.alive?
    sender&.join(5)
  end

  test "retry request records a revocation without creating execution authorization" do
    @delivery = register_original
    reconciled_predecessor
    context do
      BillingEmailConsentWorkflow.withdraw!(actor: @scenario.fetch(:seller),
        customer_id: @scenario.fetch(:draft).professional_customer_id, contact_id: @contact.id,
        recipient_digest: @delivery.recipient_digest, scope: "invoice_and_credit", request_key: SecureRandom.uuid)
    end
    request = context do
      BillingExecutionWorkflow.register_retry!(actor: @scenario.fetch(:seller), predecessor_id: @delivery.id,
        request_key: SecureRandom.uuid, eligibility: @eligibility, recipient_confirmed: true,
        recipient_digest: @delivery.recipient_digest)
    end

    assert_equal "blocked", request.status
    assert_nil request.correlation_id
    assert_equal "channel:consent_withdrawn", request.last_error_code
    assert_empty context { BillingExecutionAuthorization.where(billing_email_delivery: request) }
    evaluation = context { BillingEmailChannelEvaluation.find_by!(billing_email_delivery: request, stage: "request") }
    assert_equal [ "blocked", "consent_withdrawn" ], [ evaluation.decision, evaluation.reason_code ]
  end

  test "execution barrier links only the approved recipient declaration and keeps the original blocked" do
    failure = block_before_transport
    context { @contact.update!(archived_at: nil) }
    assert_raises(BillingEmailLab::Invalid) { start_eligibility_cycle(failure) }
    reconcile(incident: failure, outcome: "not_sent")
    incident = start_eligibility_cycle(failure)
    assert_equal incident.id, start_eligibility_cycle(failure).id
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    review = submit_eligibility_review(incident)
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    decision = decide_eligibility(incident, review)
    assert_raises(BillingEmailLab::Invalid) { register_retry(eligibility: @eligibility.merge("evidence" => "other")) }
    old_attributes = context { @delivery.reload.attributes }
    request = register_retry
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    evidence = context { authorization.billing_execution_eligibility_evidences.sole }
    assert_equal decision.id, evidence.billing_eligibility_decision_id
    assert_equal incident.id, evidence.billing_incident_id
    assert_equal old_attributes, context { @delivery.reload.attributes }
    assert_raises(ActiveRecord::StatementInvalid) { context { evidence.delete } }
    assert_raises(ActiveRecord::InvalidForeignKey) do
      context do
        BillingExecutionEligibilityEvidence.insert_all!([ evidence.attributes.except("id").merge(
          "billing_incident_id" => failure.id) ])
      end
    end
  end

  test "execution barrier blocks expired decisions until a new historically distinct cycle" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    first = start_eligibility_cycle(failure)
    review = submit_eligibility_review(first)
    decision = decide_eligibility(first, review, expires: Time.current.in_time_zone("Paris").to_date + 1)
    original_resolution = context { first.reload.attributes }
    travel_to Time.current + 2.days do
      @scenario.fetch(:session).update_columns(created_at: Time.current)
      assert_raises(BillingEmailLab::Invalid) { register_retry }
      second = start_eligibility_cycle(failure)
      assert_not_equal first.id, second.id
      assert_raises(BillingEmailLab::Invalid) { register_retry }
      newer_review = submit_eligibility_review(second, declaration: @eligibility.merge("evidence" => "NEW SYNTHETIC REFERENCE"))
      newer_decision = decide_eligibility(second, newer_review)
      request = register_retry(eligibility: newer_review.declaration)
      authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
      assert_equal [ newer_decision.id ], context { authorization.billing_execution_eligibility_evidences.pluck(:billing_eligibility_decision_id) }
      assert_equal original_resolution, context { first.reload.attributes }
      assert_equal "approved", context { decision.reload.outcome }
    end
  end

  test "execution barrier rejects stale recipient and late observations during review" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    incident = start_eligibility_cycle(failure)
    digest = Digest::SHA256.hexdigest(@contact.email_address)
    context { @contact.update!(email_address: "changed@example.invalid") }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_eligibility_review(incident, digest:) }
    review = submit_eligibility_review(incident)
    context { @contact.update!(email_address: "other@example.invalid") }
    assert_raises(BillingEligibilityDecisionWorkflow::Invalid) { decide_eligibility(incident, review) }
    context { @contact.update!(email_address: "changed@example.invalid") }
    receive_event(@delivery, type: "email.sent")
    assert_raises(BillingEligibilityDecisionWorkflow::Invalid) { decide_eligibility(incident, review) }
    assert_nil context { incident.reload.resolved_at }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
  end

  test "execution barrier serializes different retry keys after an eligibility decision" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    incident = start_eligibility_cycle(failure)
    decide_eligibility(incident, submit_eligibility_review(incident))
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            register_retry
          rescue BillingEmailLab::Invalid
            :rejected
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { threads.map(&:value) }
    assert_equal 1, results.count(:rejected)
    assert_equal 1, results.count { |result| result.is_a?(BillingEmailDelivery) }
  end

  test "execution barrier rechecks decision expiry and replacement for an existing authorization" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    first = start_eligibility_cycle(failure)
    decide_eligibility(first, submit_eligibility_review(first), expires: Time.current.in_time_zone("Paris").to_date + 1)
    key = SecureRandom.uuid
    request = register_retry(key:)
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    travel_to Time.current + 2.days do
      @scenario.fetch(:session).update_columns(created_at: Time.current)
      assert_raises(BillingEmailLab::Invalid) { register_retry(key:) }
      assert_raises(BillingEmailLab::Invalid) do
        context { BillingEmailDelivery.transaction { BillingExecutionWorkflow.verify!(request:, authorization_id: authorization.id) } }
      end
      second = start_eligibility_cycle(failure)
      decide_eligibility(second, submit_eligibility_review(second))
      assert_raises(BillingEmailLab::Invalid) do
        context { BillingEmailDelivery.transaction { BillingExecutionWorkflow.verify!(request:, authorization_id: authorization.id) } }
      end
    end
    assert_equal "pending", context { request.reload.status }
  end

  test "execution barrier rolls back the retry if the eligibility link cannot be recorded" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    incident = start_eligibility_cycle(failure)
    decide_eligibility(incident, submit_eligibility_review(incident))
    before = context { [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingExecutionEligibilityEvidence.count ] }
    replace_method(BillingExecutionEligibilityEvidence, :create!, ->(**) { raise IOError, "synthetic link failure" }) do
      assert_raises(IOError) { register_retry }
    end
    assert_equal before, context { [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingExecutionEligibilityEvidence.count ] }
  end

  test "execution barrier refuses historical decisions with no bound recipient" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    incident = start_eligibility_cycle(failure)
    context do
      review = BillingEligibilityReview.create!(shop: @scenario.fetch(:shop), billing_incident: incident,
        actor: @scenario.fetch(:seller), request_key: SecureRandom.uuid, declaration: @eligibility)
      now = Time.current
      BillingEligibilityDecision.create!(shop: @scenario.fetch(:shop), billing_incident: incident, billing_eligibility_review: review,
        actor: @scenario.fetch(:seller), request_key: SecureRandom.uuid, outcome: "approved",
        evidence_obtained_on: now.to_date, accounting_evidence_reference: "SYNTHETIC",
        accounting_confirmed_on: now.to_date, decided_at: now)
      incident.update!(resolved_at: now, resolved_by: @scenario.fetch(:seller), resolution_reason: "eligibility_review_approved")
    end
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    fresh = start_eligibility_cycle(failure)
    assert_not_equal incident.id, fresh.id
    decide_eligibility(fresh, submit_eligibility_review(fresh))
    assert_instance_of BillingEmailDelivery, register_retry
  end

  test "execution barrier blocks an authorized retry when a late contradiction arrives after eligibility approval" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    incident = start_eligibility_cycle(failure)
    decide_eligibility(incident, submit_eligibility_review(incident))
    request = register_retry
    receive_event(@delivery, type: "email.sent")
    replace_method(BillingResendTransport, :enabled?, -> { true }) do
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
        assert_raises(BillingEmailLab::Invalid) { run_job(request) }
      end
    end
    assert_equal "pending", context { request.reload.status }
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  end

  test "execution barrier simulation routes are test only and owner only" do
    audit = AccessRegistry.audit(Rails.application.routes.routes)
    assert_empty audit[:unregistered]
    assert_empty audit[:stale]
    assert_empty audit[:retargeted]
    entries = AccessRegistry.entries.values.select do |entry|
      entry.to.start_with?("seller/billing_retry_simulations#", "seller/billing_eligibility_review_cycles#")
    end
    assert_equal 3, entries.size
    assert entries.all?(&:seller_owner_only?)
    assert entries.all? { |entry| entry.applies_to?("test") && !entry.applies_to?("production") }
  end

  test "execution barrier simulation interface never enqueues or calls transport" do
    failure = block_before_transport
    context { @contact.update!(archived_at: nil) }
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = jar[:session_id]
    routes = Rails.application.routes.url_helpers
    client.get(routes.personal_notifications_path)
    assert_includes client.response.body, I18n.t("billing_delivery_reconciliations.open")
    reconcile(incident: failure, outcome: "not_sent")
    client.post(routes.seller_billing_incident_eligibility_review_cycle_path(failure), params: { shop_context_version: 1 })
    assert_equal 302, client.response.status
    assert_includes client.response.headers["Cache-Control"], "no-store"
    incident = context { BillingIncident.open.find_by!(billing_email_delivery_id: @delivery.id, kind: "eligibility_expired") }
    client.follow_redirect!
    assert_equal 200, client.response.status
    assert_includes client.response.body, @contact.email_address
    decision = decide_eligibility(incident, submit_eligibility_review(incident))
    before_delivery = context { @delivery.reload.attributes }
    client.get(routes.new_seller_billing_incident_retry_simulation_path(failure))
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("billing_retry_simulations.notice")
    assert_includes client.response.headers["Cache-Control"], "no-store"
    form = Nokogiri::HTML(client.response.body).at_css("form[action='#{routes.seller_billing_incident_retry_simulation_path(failure)}']")
    key = form.at_css("input[name='billing_retry_simulation[request_key]']")["value"]
    params = { shop_context_version: 1, billing_retry_simulation: {
      request_key: key, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address), recipient_confirmed: "true",
      eligibility: @eligibility.transform_values(&:to_s) } }
    replace_method(BillingEmailLab, :enqueue_original!, ->(**) { flunk "enqueue must not run" }) do
      replace_method(BillingResendDeliveryJob, :perform_later, ->(*) { flunk "job must not be queued" }) do
        replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
          client.post(routes.seller_billing_incident_retry_simulation_path(failure), params:)
        end
      end
    end
    assert_equal 302, client.response.status
    request = context { BillingEmailDelivery.find_by!(request_key: key) }
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    assert_equal [ decision.id ], context { authorization.billing_execution_eligibility_evidences.pluck(:billing_eligibility_decision_id) }
    assert_equal before_delivery, context { @delivery.reload.attributes }
    assert_equal "pending", request.status
    Rails.configuration.x.billing_mail_lab_enabled = false
    client.get(routes.new_seller_billing_incident_retry_simulation_path(failure))
    assert_equal 404, client.response.status
  end

  test "execution barrier simulation routes deny collaborators and other shops" do
    failure = block_before_transport
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(archived_at: nil) }
    staff = User.create!(email_address: "retry-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(shop: @scenario.fetch(:shop), permission:, granted_by: @scenario.fetch(:seller),
          granted_at: Time.current)
      end
    end
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = session.id
    client.cookies["session_id"] = jar[:session_id]
    routes = Rails.application.routes.url_helpers
    client.get(routes.new_seller_billing_incident_retry_simulation_path(failure))
    assert_equal 404, client.response.status
    client.post(routes.seller_billing_incident_eligibility_review_cycle_path(failure), params: { shop_context_version: 1 })
    assert_equal 404, client.response.status
    assert_equal 0, context { BillingIncident.where(billing_email_delivery_id: @delivery.id, kind: "eligibility_expired").count }
    other = build_scenario(two_notes: false)
    other_jar = ActionDispatch::TestRequest.create.cookie_jar
    other_jar.signed[:session_id] = other.fetch(:session).id
    client.cookies["session_id"] = other_jar[:session_id]
    client.get(routes.new_seller_billing_incident_retry_simulation_path(failure))
    assert_equal 404, client.response.status
  end

  test "execution barrier requires a matching authorization in new workers" do
    shop_id = @scenario.fetch(:shop).id
    legacy = context do
      BillingEmailDelivery.create!(@delivery.attributes.except("id", "created_at", "updated_at").merge(
        "request_key" => SecureRandom.uuid, "correlation_id" => SecureRandom.uuid))
    end
    replace_method(BillingResendTransport, :enabled?, -> { true }) do
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
        assert_raises(BillingEmailLab::Invalid) { BillingResendDeliveryJob.perform_now(shop_id, @delivery.id) }
        assert_raises(BillingEmailLab::Invalid) { BillingResendDeliveryJob.perform_now(shop_id, @delivery.id, -1) }
        assert_raises(BillingEmailLab::Invalid) { BillingResendDeliveryJob.perform_now(shop_id, legacy.id) }
        assert_raises(ActiveRecord::RecordNotFound) do
          context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: legacy.id) }
        end
      end
    end
    assert_equal "pending", context { @delivery.reload.status }
    assert_equal "pending", context { legacy.reload.status }
  end

  test "execution barrier serializes different keys and preserves idempotence" do
    decision = reconciled_predecessor
    start = Queue.new
    keys = 2.times.map { SecureRandom.uuid }
    workers = keys.map do |key|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            [ key, register_retry(key:) ]
          rescue BillingEmailLab::Invalid
            [ key, :rejected ]
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { workers.map(&:value) }
    assert_equal 1, results.count { |_key, result| result == :rejected }
    key, request = results.find { |_key, result| result.is_a?(BillingEmailDelivery) }
    assert_equal request.id, register_retry(key:).id
    assert_raises(BillingEmailLab::Invalid) { register_retry(key:, eligibility: @eligibility.merge("evidence" => "different")) }
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    assert_equal @delivery.id, authorization.predecessor_delivery_id
    assert_equal [ decision.id ], context { authorization.billing_execution_evidences.pluck(:billing_delivery_reconciliation_id) }
    assert_not_equal @delivery.correlation_id, request.correlation_id
    assert_equal "blocked", context { @delivery.reload.status }
    assert_raises(ActiveRecord::StatementInvalid) { context { authorization.delete } }
    evidence = context { authorization.billing_execution_evidences.first! }
    assert_raises(ActiveRecord::StatementInvalid) do
      context { evidence.update_columns(billing_email_delivery_id: request.id) }
    end
  end

  test "execution barrier rejects a late contradiction before enqueue" do
    reconciled_predecessor
    request = register_retry
    receive_event(@delivery, type: "email.sent", email_id: SecureRandom.uuid)
    replace_method(BillingResendTransport, :enabled?, -> { true }) do
      assert_raises(BillingEmailLab::Invalid) do
        context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: request.id) }
      end
    end
    assert_equal "pending", context { request.reload.status }
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  end

  test "execution barrier stops a claimed successor when a contradiction arrives before transport" do
    reconciled_predecessor
    request = register_retry
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id, authorization.id)
    claimed = Queue.new
    release = Queue.new
    sender = nil
    original = job.method(:claim)
    job.define_singleton_method(:claim) do |shop, delivery_id, authorization_id|
      result = original.call(shop, delivery_id, authorization_id)
      claimed << true
      release.pop
      result
    end
    replace_method(BillingResendTransport, :enabled?, -> { true }) do
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
        sender = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            assert_raises(BillingResendDeliveryJob::Blocked) { job.perform_now }
          end
        end
        Timeout.timeout(10) { claimed.pop }
        receive_event(@delivery, type: "email.sent")
        release << true
        Timeout.timeout(15) { sender.value }
      end
    end
    assert_equal "blocked", context { request.reload.status }
  ensure
    release << true if release && sender&.alive?
    sender&.join(2)
  end

  test "execution barrier rejects unresolved or contradictory predecessors" do
    failure = block_before_transport
    context { @contact.update!(archived_at: nil) }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    reconcile(incident: failure, outcome: "not_sent")
    receive_event(@delivery, type: "email.sent")
    assert_raises(BillingEmailLab::Invalid) { register_retry }
  end

  test "execution barrier permits one synthetic execution of a new authorized request" do
    reconciled_predecessor
    request = register_retry
    calls = []
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**args) { calls << args }) do
      run_job(request)
      run_job(request)
      run_job(@delivery)
    end
    assert_equal 1, calls.size
    assert_equal context { Digest::SHA256.hexdigest(@original_file.verified_bytes!) }, Digest::SHA256.hexdigest(calls.first.fetch(:bytes))
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
    assert_equal "blocked", context { @delivery.reload.status }
  end

  test "execution barrier rolls back request and authorization if evidence insertion fails" do
    reconciled_predecessor
    before = context { [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingExecutionEvidence.count ] }
    replace_method(BillingExecutionEvidence, :create!, ->(**) { raise IOError, "synthetic evidence failure" }) do
      assert_raises(IOError) { register_retry }
    end
    assert_equal before, context { [ BillingEmailDelivery.count, BillingExecutionAuthorization.count, BillingExecutionEvidence.count ] }
  end

  test "execution barrier requires current owner session contact and eligibility" do
    reconciled_predecessor
    assert_raises(BillingEmailLab::Invalid) { register_retry(eligibility: @eligibility.merge("consent" => false)) }
    context { @contact.update!(archived_at: Time.current) }
    assert_raises(ActiveRecord::RecordNotFound) { register_retry }
    context { @contact.update!(archived_at: nil) }
    @scenario.fetch(:session).update_columns(selected_shop_id: nil, shop_context_version: 2)
    assert_raises(Pundit::NotAuthorizedError) { register_retry }
    other = build_scenario(two_notes: false)
    assert_raises(ActiveRecord::RecordNotFound) { register_retry(scenario: other) }
  end

  test "execution barrier alerts when contradiction arrives after simulated transport starts" do
    reconciled_predecessor
    request = register_retry
    started = Queue.new
    release = Queue.new
    observer_pid = Queue.new
    sender = observer = nil
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { started << true; release.pop }) do
      sender = Thread.new { ActiveRecord::Base.connection_pool.with_connection { run_job(request) } }
      Timeout.timeout(10) { started.pop }
      observer = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          observer_pid << connection.raw_connection.backend_pid
          receive_event(@delivery, type: "email.sent", email_id: SecureRandom.uuid)
        end
      end
      pid = Timeout.timeout(10) { observer_pid.pop }
      Timeout.timeout(10) do
        sleep 0.01 until ActiveRecord::Base.connection.raw_connection.exec_params(
          "SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [ pid ]).getvalue(0, 0) == "Lock"
      end
      release << true
      Timeout.timeout(15) { [ sender.value, observer.value ] }
    end
    assert_equal "simulated_accepted", context { request.reload.status }
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  ensure
    release << true if release && sender&.alive?
    sender&.join(2)
    observer&.join(2)
  end
end

class BillingCreditSimulationWorkflowTest < BillingExecutionWorkflowFixtures
  def setup
    super
    return unless name.start_with?("test_credit_simulation_")

    line = context { @invoice.billing_invoice_lines.first! }
    @credit_document = credit(invoice: @invoice, lines: [ { original_line_id: line.id, quantity: "1" } ],
      expected: { base_cents: 100, tax_cents: 20, total_cents: 120 })
    @credit_file = context { BillingDocumentFile.find_by!(billing_document: @credit_document, kind: "synthetic_original_pdf") }
    @delivery = register_credit
  end

  def register_credit(file: @credit_file, contact: @contact, key: SecureRandom.uuid, scenario: @scenario)
    grant_test_consent!(scenario:, contact_id: contact.id)
    context(scenario) do
      BillingEmailLab.register_credit_simulation!(actor: scenario.fetch(:seller), document_id: @credit_document.id,
        file_id: file.id, contact_id: contact.id, request_key: key, eligibility: @eligibility, recipient_confirmed: true)
    end
  end

  def credit_failure
    context do
      @delivery.update!(status: "blocked", attempted_at: Time.current, last_error_code: "revalidation:Synthetic")
      BillingIncident.record_delivery!(kind: "job_failed", delivery: @delivery)
    end
  end

  test "credit simulation uses its own original and isolated eligibility decisions without transport" do
    credit_delivery = @delivery
    @delivery = register_original
    today = Time.current.in_time_zone("Paris").to_date
    invoice_incident = context do
      @delivery.update_columns(eligibility: @eligibility.merge("review_on" => (today - 1).iso8601))
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: @delivery)
    end
    invoice_decision = decide_eligibility(invoice_incident, submit_eligibility_review(invoice_incident))
    @delivery = credit_delivery
    failure = credit_failure
    reconcile(incident: failure, outcome: "not_sent")
    credit_incident = start_eligibility_cycle(failure)
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    credit_decision = decide_eligibility(credit_incident, submit_eligibility_review(credit_incident))
    previous = context { @delivery.reload.attributes }
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = jar[:session_id]
    routes = Rails.application.routes.url_helpers
    client.get(routes.new_seller_billing_incident_retry_simulation_path(failure))
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("billing_retry_simulations.credit_title")
    assert_includes client.response.body, I18n.t("billing_retry_simulations.credit_reference",
      credit: @credit_document.number, invoice: @invoice.number)
    assert_includes client.response.headers["Cache-Control"], "no-store"
    form = Nokogiri::HTML(client.response.body).at_css("form[action='#{routes.seller_billing_incident_retry_simulation_path(failure)}']")
    key = form.at_css("input[name='billing_retry_simulation[request_key]']")["value"]
    params = { shop_context_version: 1, billing_retry_simulation: {
      request_key: key, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address),
      recipient_confirmed: "true", eligibility: @eligibility.transform_values(&:to_s) } }
    replace_method(BillingEmailLab, :enqueue_original!, ->(**) { flunk "enqueue must not run" }) do
      replace_method(BillingResendDeliveryJob, :perform_later, ->(*) { flunk "job must not be queued" }) do
        replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
          client.post(routes.seller_billing_incident_retry_simulation_path(failure), params:)
        end
      end
    end
    assert_equal 302, client.response.status
    request = context { BillingEmailDelivery.find_by!(request_key: key) }
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    evidence = context { authorization.billing_execution_eligibility_evidences.sole }
    assert_equal @credit_document.id, request.billing_document_id
    assert_equal @credit_file.id, request.billing_document_file_id
    assert_equal @invoice.id, context { request.billing_document.original_invoice_id }
    assert_equal credit_decision.id, evidence.billing_eligibility_decision_id
    assert_not_equal invoice_decision.id, evidence.billing_eligibility_decision_id
    assert_equal previous, context { @delivery.reload.attributes }
    assert_raises(ActiveRecord::InvalidForeignKey) do
      context do
        BillingExecutionEligibilityEvidence.insert_all!([ evidence.attributes.except("id").merge(
          "billing_incident_id" => invoice_incident.id, "billing_eligibility_decision_id" => invoice_decision.id) ])
      end
    end
  end

  test "credit simulation rejects incomplete history and does not alter it" do
    failure = credit_failure
    reconcile(incident: failure, outcome: "not_sent")
    context do
      BillingEmailDelivery.create!(shop: @scenario.fetch(:shop), billing_document: @credit_document,
        billing_document_file: @credit_file, professional_customer_id: @delivery.professional_customer_id,
        professional_contact_id: @contact.id, actor: @scenario.fetch(:seller), request_key: SecureRandom.uuid,
        recipient_digest: Digest::SHA256.hexdigest(@contact.email_address), eligibility: @eligibility, status: "blocked")
    end
    count = context { BillingEmailDelivery.where(billing_document: @credit_document).count }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    assert_raises(BillingEmailLab::Invalid) { register_credit(key: @delivery.request_key) }
    assert_equal count, context { BillingEmailDelivery.where(billing_document: @credit_document).count }
  end

  test "credit simulation blocks a changed recipient or a history without authorization" do
    failure = credit_failure
    reconcile(incident: failure, outcome: "not_sent")
    context { @contact.update!(email_address: "different@example.invalid") }
    assert_raises(BillingEmailLab::Invalid) { register_retry }
    context { @contact.update!(email_address: "recipient@example.invalid") }
    @delivery = context do
      BillingEmailDelivery.create!(shop: @scenario.fetch(:shop), billing_document: @credit_document,
        billing_document_file: @credit_file, professional_customer_id: @delivery.professional_customer_id,
        professional_contact_id: @contact.id, actor: @scenario.fetch(:seller), request_key: SecureRandom.uuid,
        request_session: @scenario.fetch(:session), shop_context_version: 1, recipient_confirmed_at: Time.current,
        correlation_id: SecureRandom.uuid, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address),
        eligibility: @eligibility, status: "blocked", attempted_at: Time.current, last_error_code: "revalidation:Synthetic")
    end
    assert_raises(BillingEmailLab::Invalid) { register_retry }
  end

  test "credit simulation rejects the invoice file and denies nonowners or other tenants" do
    assert_not BillingDocumentPolicy.new(@scenario.fetch(:seller), @credit_document).email?
    assert_raises(Pundit::NotAuthorizedError) do
      context do
        BillingEmailLab.register_original!(actor: @scenario.fetch(:seller), document_id: @credit_document.id,
          file_id: @credit_file.id, contact_id: @contact.id, request_key: SecureRandom.uuid, eligibility: @eligibility,
          recipient_confirmed: true)
      end
    end
    assert_raises(ActiveRecord::RecordNotFound) { register_credit(file: @original_file) }
    failure = credit_failure
    reconcile(incident: failure, outcome: "not_sent")
    staff = User.create!(email_address: "credit-retry-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context { ShopStaffMembership.create!(user: staff, accepted_at: Time.current) }
    assert_raises(Pundit::NotAuthorizedError) { register_retry(scenario: @scenario.merge(seller: staff, session:)) }
    original_contact = @contact
    other = build_scenario(two_notes: false)
    @contact = original_contact
    assert_raises(ActiveRecord::RecordNotFound) { register_credit(scenario: other) }
  end

  test "credit simulation rejects a contact from another customer of the same shop" do
    other_contact = context do
      customer = ProfessionalCustomer.create!(name: "Other synthetic customer", payment_terms: "Synthetic terms")
      customer.professional_contacts.create!(shop: @scenario.fetch(:shop), name: "Other synthetic contact",
        email_address: "other@example.invalid", functions: %w[billing])
    end
    assert_raises(ActiveRecord::RecordNotFound) { register_credit(contact: other_contact) }
    context do
      @delivery.update!(professional_customer_id: other_contact.professional_customer_id,
        professional_contact_id: other_contact.id)
    end
    failure = credit_failure
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: failure, outcome: "not_sent") }
    assert_nil context { failure.reload.resolved_at }
  end

  test "credit simulation queues and executes only locally with authorization" do
    failure = credit_failure
    reconcile(incident: failure, outcome: "not_sent")
    request = register_retry
    seen = []
    replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { seen << bytes }) do
      job = context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: request.id) }
      assert job.successfully_enqueued?
      run_job(request)
    end
    assert_equal [ context { Digest::SHA256.hexdigest(@credit_file.verified_bytes!) } ], seen.map { |value| Digest::SHA256.hexdigest(value) }
    assert_equal "simulated_accepted", context { request.reload.status }
    assert_nil request.resend_email_id
  end

  test "credit simulation serializes different keys and blocks late contradictions" do
    failure = credit_failure
    reconcile(incident: failure, outcome: "not_sent")
    start = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            register_retry
          rescue BillingEmailLab::Invalid
            :rejected
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { threads.map(&:value) }
    assert_equal 1, results.count(:rejected)
    request = results.find { |result| result.is_a?(BillingEmailDelivery) }
    assert request
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    receive_event(@delivery, type: "email.sent")
    assert_raises(BillingEmailLab::Invalid) do
      context { BillingEmailDelivery.transaction { BillingExecutionWorkflow.verify!(request:, authorization_id: authorization.id) } }
    end
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: @delivery.id, kind: "delivery_uncertain") }
  end
end

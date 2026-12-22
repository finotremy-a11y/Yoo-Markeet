require_relative "billing_incident_test"

class BillingDeliveryReconciliationWorkflowFixtures < BillingIncidentFixtures
  @billing_fixture_class = true

  def setup
    super
    return unless name.start_with?("test_reconciliation_workflow_")

    historical_tests = %w[
      test_reconciliation_workflow_accepts_a_signed_event_without_claiming_delivery_and_flags_a_later_bounce
      test_reconciliation_workflow_alerts_on_a_signed_conflicting_provider_identity_without_accepting_it
      test_reconciliation_workflow_distinguishes_old_and_newly_failed_queue_executions
      test_reconciliation_workflow_never_loses_a_concurrent_contradictory_event
    ]
    @delivery = historical_tests.include?(name) ? register_historical_original : register_original
  end

  def reconcile(incident:, outcome:, event: nil, reference: "SYNTHETIC REFERENCE", key: SecureRandom.uuid, scenario: @scenario)
    context(scenario) do
      BillingDeliveryReconciliationWorkflow.decide!(actor: scenario.fetch(:seller), incident_id: incident.id,
        request_key: key, outcome:, event_id: event&.id, evidence_reference: reference, attested: true)
    end
  end

  def incident(kind)
    context { BillingIncident.open.find_by!(kind:, billing_email_delivery_id: @delivery.id) }
  end

  def block_before_transport
    context { @contact.update!(archived_at: Time.current) }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
        assert_raises(BillingResendDeliveryJob::Blocked) { run_job(@delivery) }
      end
    end
    BillingIncidentMonitorJob.perform_now
    incident("job_failed")
  end
end

class BillingDeliveryReconciliationWorkflowTest < BillingDeliveryReconciliationWorkflowFixtures
  test "reconciliation workflow preserves a pretransport failure and a late contradiction creates one alert" do
    failure = block_before_transport
    key = SecureRandom.uuid
    before_delivery = context { @delivery.reload.attributes }
    decision = reconcile(incident: failure, outcome: "not_sent", key:)
    assert_equal decision.id, reconcile(incident: failure, outcome: "not_sent", key:).id
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) do
      reconcile(incident: failure, outcome: "indeterminate", key:)
    end
    assert_equal decision.decided_at, context { failure.reload.resolved_at }
    assert_equal before_delivery, context { @delivery.reload.attributes }
    BillingIncidentMonitorJob.perform_now
    assert_equal 1, context { BillingIncident.where(kind: "job_failed", billing_email_delivery_id: @delivery.id).count }

    receive_event(@delivery, type: "email.sent")
    late = incident("delivery_uncertain")
    assert_nil context { late.resolved_at }
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: late.id).count
    BillingIncidentMonitorJob.perform_now
    assert_equal 1, context { BillingIncident.open.where(kind: "delivery_uncertain", billing_email_delivery_id: @delivery.id).count }
    context { @contact.update!(archived_at: nil) }
    assert_raises(BillingEmailLab::Invalid) { register_original }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "old job must not send" }) { run_job(@delivery) }
    end
  end

  test "reconciliation workflow requires an actual compatible observation and keeps unknown cases open" do
    context { @delivery.update!(status: "simulated_unknown", attempted_at: Time.current) }
    BillingIncidentMonitorJob.perform_now
    alert = incident("delivery_uncertain")
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome: "not_sent") }
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome: "accepted") }
    result = reconcile(incident: alert, outcome: "indeterminate")
    assert_equal "indeterminate", result.outcome
    assert_nil context { alert.reload.resolved_at }

    sent = receive_event(@delivery, type: "email.sent")
    receive_event(@delivery, type: "email.failed")
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome: "accepted", event: sent) }
    assert_nil context { alert.reload.resolved_at }
    assert_raises(BillingEmailLab::Invalid) { register_original }
  end

  test "reconciliation workflow records an unexpected provider event before resolving a blocked job" do
    failure = block_before_transport
    event = receive_event(@delivery, type: "email.sent")
    alert = incident("delivery_uncertain")
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: failure, outcome: "not_sent") }
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome: "accepted", event:) }
    assert_nil context { failure.reload.resolved_at }
  end

  test "reconciliation workflow accepts a signed event without claiming delivery and flags a later bounce" do
    context { @delivery.update!(status: "simulated_unknown", attempted_at: Time.current) }
    event = receive_event(@delivery, type: "email.sent")
    BillingIncidentMonitorJob.perform_now
    original = incident("delivery_uncertain")
    result = reconcile(incident: original, outcome: "accepted", event:)
    assert_equal result.decided_at, context { original.reload.resolved_at }
    assert_equal "simulated_unknown", context { @delivery.reload.status }
    BillingIncidentMonitorJob.perform_now
    assert_equal 1, context { BillingIncident.where(kind: "delivery_uncertain", billing_email_delivery_id: @delivery.id).count }

    receive_event(@delivery, type: "email.bounced")
    alert = incident("delivery_uncertain")
    assert_not_equal original.id, alert.id
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: alert.id).count
    assert_raises(BillingEmailLab::Invalid) { register_original }
  end

  test "reconciliation workflow alerts on a signed conflicting provider identity without accepting it" do
    context { @delivery.update!(status: "simulated_unknown", attempted_at: Time.current) }
    event = receive_event(@delivery, type: "email.sent")
    BillingIncidentMonitorJob.perform_now
    original = incident("delivery_uncertain")
    reconcile(incident: original, outcome: "accepted", event:)
    body = event_payload(@delivery, type: "email.failed", email_id: SecureRandom.uuid)
    headers = event_headers(body)
    2.times { assert_raises(BillingResendEvents::Conflict) { BillingResendEvents.receive!(**headers) } }
    alert = incident("delivery_uncertain")
    assert_not_equal original.id, alert.id
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: alert.id).count
    assert_equal 1, context { @delivery.billing_email_delivery_events.count }
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome: "accepted", event:) }
    assert_nil context { alert.reload.resolved_at }
  end

  test "reconciliation workflow distinguishes old and newly failed queue executions" do
    context { @delivery.update!(status: "simulated_unknown", attempted_at: Time.current) }
    sent = receive_event(@delivery, type: "email.sent")
    create_failure = lambda do
      authorization_id = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: @delivery).id }
      job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, @delivery.id, authorization_id)
      envelope = SolidQueue::Job.create!(class_name: job.class.name, queue_name: "billing_mail",
        active_job_id: job.job_id, arguments: job.serialize)
      SolidQueue::ReadyExecution.where(job_id: envelope.id).delete_all
      SolidQueue::FailedExecution.create!(job: envelope, error: { "exception_class" => "IOError" })
    end
    create_failure.call
    BillingIncidentMonitorJob.perform_now
    old = incident("job_failed")
    reconcile(incident: old, outcome: "accepted", event: sent)
    BillingIncidentMonitorJob.perform_now
    assert_equal 1, context { BillingIncident.where(kind: "job_failed", billing_email_delivery_id: @delivery.id).count }
    create_failure.call
    BillingIncidentMonitorJob.perform_now
    assert_not_equal old.id, incident("job_failed").id
    assert_equal 2, context { BillingIncident.where(kind: "job_failed", billing_email_delivery_id: @delivery.id).count }
  end

  test "reconciliation workflow rolls back its record when resolution fails" do
    failure = block_before_transport
    fail_resolution = ->(record) { raise BillingDeliveryReconciliationWorkflow::Invalid if record.resolved_at? }
    BillingIncident.set_callback(:update, :before, fail_resolution)
    begin
      assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: failure, outcome: "not_sent") }
    ensure
      BillingIncident.skip_callback(:update, :before, fail_resolution)
    end
    assert_nil context { failure.reload.resolved_at }
    assert_equal 0, context { BillingDeliveryReconciliation.count }
  end

  test "reconciliation workflow serializes conflicting concurrent decisions" do
    failure = block_before_transport
    key = SecureRandom.uuid
    start = Queue.new
    workers = %w[FIRST SECOND].map do |reference|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            reconcile(incident: failure, outcome: "not_sent", reference:, key:)
          rescue BillingDeliveryReconciliationWorkflow::Invalid
            :rejected
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { workers.map(&:value) }
    assert_equal 1, results.count(:rejected)
    assert_equal 1, results.count { |value| value.is_a?(BillingDeliveryReconciliation) }
    assert_equal 1, context { BillingDeliveryReconciliation.count }
  end

  test "reconciliation workflow never loses a concurrent contradictory event" do
    context { @delivery.update!(status: "simulated_unknown", attempted_at: Time.current) }
    sent = receive_event(@delivery, type: "email.sent")
    BillingIncidentMonitorJob.perform_now
    original = incident("delivery_uncertain")
    start = Queue.new
    workers = [
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            reconcile(incident: original, outcome: "accepted", event: sent)
          rescue BillingDeliveryReconciliationWorkflow::Invalid
            :rejected
          end
        end
      end,
      Thread.new { ActiveRecord::Base.connection_pool.with_connection { start.pop; receive_event(@delivery, type: "email.failed") } }
    ]
    2.times { start << true }
    Timeout.timeout(15) { workers.each(&:value) }
    assert context { BillingIncident.open.exists?(kind: "delivery_uncertain", billing_email_delivery_id: @delivery.id) }
    assert_raises(BillingEmailLab::Invalid) { register_original }
  end

  test "reconciliation workflow does not claim queued jobs after an incident" do
    alert = context { BillingIncident.record_delivery!(kind: "job_failed", delivery: @delivery) }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "old job must not send" }) do
        run_job(@delivery)
        assert_raises(BillingEmailLab::Invalid) { context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: @delivery.id) } }
      end
    end
    assert_equal "pending", context { @delivery.reload.status }
    assert_nil context { alert.reload.resolved_at }
  end

  test "reconciliation workflow stops a claimed job when an incident arrives before transport" do
    claimed = Queue.new
    release = Queue.new
    sender = nil
    authorization_id = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: @delivery).id }
    job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, @delivery.id, authorization_id)
    original = job.method(:claim)
    job.define_singleton_method(:claim) do |shop, delivery_id, supplied_authorization_id|
      result = original.call(shop, delivery_id, supplied_authorization_id)
      claimed << true
      release.pop
      result
    end
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { flunk "transport must not run" }) do
        sender = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            assert_raises(BillingResendDeliveryJob::Blocked) { job.perform_now }
          end
        end
        Timeout.timeout(10) { claimed.pop }
        context { BillingIncident.record_delivery!(kind: "job_failed", delivery: @delivery) }
        release << true
        Timeout.timeout(15) { sender.value }
      end
    end
    assert_equal "blocked", context { @delivery.reload.status }
  ensure
    release << true if release && sender&.alive?
    sender&.join(2)
  end

  test "reconciliation workflow deduplicates concurrent observations and alerts" do
    start = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          context { BillingDeliveryObserver.observe!(delivery: @delivery, kind: "job_failed", source_key: "queue:1:1") }
        end
      end
    end
    2.times { start << true }
    assert_equal 1, Timeout.timeout(15) { workers.map(&:value).map(&:id).uniq.size }
    alert = incident("job_failed")
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: alert.id).count
  end

  test "reconciliation workflow cannot treat an interrupted local simulation as not sent" do
    started = Queue.new
    observer_pid = Queue.new
    release = Queue.new
    sender = nil
    observer = nil
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "Resend must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(bytes:) { started << true; release.pop; raise IOError, "synthetic failure" }) do
        sender = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            assert_raises(IOError) { run_job(@delivery) }
          end
        end
        Timeout.timeout(10) { started.pop }
        observer = Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            observer_pid << ActiveRecord::Base.connection.raw_connection.backend_pid
            context { BillingIncident.record_delivery!(kind: "delivery_uncertain", delivery: @delivery) }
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
    end
    BillingIncidentMonitorJob.perform_now
    assert_equal "simulating", context { @delivery.reload.status }
    assert_nil @delivery.resend_email_id
    alert = incident("delivery_uncertain")
    assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) { reconcile(incident: alert, outcome: "not_sent") }
    assert_nil context { alert.reload.resolved_at }
    assert_raises(BillingEmailLab::Invalid) { register_original }
  ensure
    release << true if release && sender&.alive?
    sender&.join(2)
    observer&.join(2)
  end

  test "reconciliation workflow authorizes only the current owner and preserves history" do
    failure = block_before_transport
    old_owner = @scenario.fetch(:seller)
    shop = @scenario.fetch(:shop)
    owner = User.create!(email_address: "reconciliation-owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    shop.update!(user: owner)
    session = owner.sessions.create!(selected_shop_id: shop.id, shop_context_version: 1)
    assert_raises(Pundit::NotAuthorizedError) { reconcile(incident: failure, outcome: "not_sent") }
    decision = reconcile(incident: failure, outcome: "not_sent", scenario: @scenario.merge(seller: owner, session:))
    assert_equal owner.id, decision.actor_id
    assert_equal old_owner.id, context { @delivery.reload.actor_id }
    other = build_scenario(two_notes: false)
    assert_raises(ActiveRecord::RecordNotFound) { reconcile(incident: failure, outcome: "not_sent", scenario: other) }
  end

  test "reconciliation workflow denies staff and revoked sessions" do
    failure = block_before_transport
    staff = User.create!(email_address: "reconciliation-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(shop: @scenario.fetch(:shop), permission:, granted_by: @scenario.fetch(:seller),
          granted_at: Time.current)
      end
    end
    assert_raises(Pundit::NotAuthorizedError) do
      reconcile(incident: failure, outcome: "not_sent", scenario: @scenario.merge(seller: staff, session:))
    end
    @scenario.fetch(:session).update_columns(selected_shop_id: nil, shop_context_version: 2)
    assert_raises(Pundit::NotAuthorizedError) { reconcile(incident: failure, outcome: "not_sent") }
    assert_nil context { failure.reload.resolved_at }
  end

  test "reconciliation workflow keeps database records immutable" do
    failure = block_before_transport
    decision = reconcile(incident: failure, outcome: "not_sent")
    observation = context { BillingDeliveryObservation.where(billing_email_delivery: @delivery).first! }
    assert_raises(ActiveRecord::StatementInvalid) { context { decision.update_columns(outcome: "accepted") } }
    assert_raises(ActiveRecord::StatementInvalid) { context { BillingDeliveryObservation.where(id: observation.id).delete_all } }
    unrelated = context { BillingIncident.record_issuer!(shop: @scenario.fetch(:shop), issuer_id: @issuer.id) }
    assert_raises(ActiveRecord::InvalidForeignKey) do
      context do
        BillingDeliveryReconciliation.insert_all!([ decision.attributes.except("id").merge(
          "request_key" => SecureRandom.uuid, "billing_incident_id" => unrelated.id) ])
      end
    end
  end

  test "reconciliation workflow form requires evidence and is test only" do
    failure = block_before_transport
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = jar[:session_id]
    routes = Rails.application.routes.url_helpers
    path = routes.new_seller_billing_incident_delivery_reconciliation_path(failure)
    client.get(path)
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("billing_delivery_reconciliations.notice")
    assert_includes client.response.headers["Cache-Control"], "no-store"
    values = { request_key: SecureRandom.uuid, outcome: "accepted", event_id: "",
      evidence_reference: "SYNTHETIC", attested: "true" }
    client.post(routes.seller_billing_incident_delivery_reconciliation_path(failure),
      params: { shop_context_version: 1, billing_delivery_reconciliation: values })
    assert_equal 422, client.response.status
    assert_nil context { failure.reload.resolved_at }
    values[:outcome] = "not_sent"
    client.post(routes.seller_billing_incident_delivery_reconciliation_path(failure),
      params: { shop_context_version: 1, billing_delivery_reconciliation: values })
    assert_equal 302, client.response.status
    assert context { failure.reload.resolved_at? }
    Rails.configuration.x.billing_mail_lab_enabled = false
    client.get(path)
    assert_equal 404, client.response.status
  end

  test "reconciliation workflow routes are registered for owners in test only" do
    audit = AccessRegistry.audit(Rails.application.routes.routes)
    assert_empty audit[:unregistered]
    assert_empty audit[:stale]
    assert_empty audit[:retargeted]
    entries = AccessRegistry.entries.values.select { |entry| entry.to.start_with?("seller/billing_delivery_reconciliations#") }
    assert_equal 2, entries.size
    assert entries.all?(&:seller_owner_only?)
    assert entries.all? { |entry| entry.applies_to?("test") && !entry.applies_to?("production") }
  end
end

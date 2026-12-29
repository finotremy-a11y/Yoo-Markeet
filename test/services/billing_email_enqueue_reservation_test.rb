require_relative "billing_resend_lab_test"

class BillingEmailEnqueueReservationTest < BillingResendLabFixtures
  def setup
    @v5_previous_billing_enabled = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true if ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1"
    super
  end

  def teardown
    super
  ensure
    Rails.configuration.x.billing_enabled = @v5_previous_billing_enabled
  end

  setup do
    @previous_adapter = BillingResendDeliveryJob.queue_adapter
    BillingResendDeliveryJob.queue_adapter = :test
  end

  teardown do
    BillingResendDeliveryJob.queue_adapter = @previous_adapter if @previous_adapter
  end

  def enqueue(request)
    context { BillingEmailLab.enqueue_original!(actor: @scenario.fetch(:seller), delivery_id: request.id) }
  end

  def deliver_professional_order(order)
    result = super
    return result unless ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1"

    @seller_session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.session = @seller_session
    note = order.reload.delivery_note
    items = order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity } }
    BillingB2bDeliveryProofWorkflow.record!(note:, actual_at: note.delivered_at.in_time_zone("Paris").iso8601(6),
      items:, request_key: SecureRandom.uuid)
    review = BillingB2bDeliveryProofWorkflow.read_for_review!(note:, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note:, view_event_id: review.view_event_id, request_key: SecureRandom.uuid)
    result
  end

  def issue(scenario = @scenario, key: SecureRandom.uuid)
    return super unless ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1"

    notes = scenario.fetch(:notes)
    details = scenario.fetch(:legal_details).deep_dup
    details[:fresh_produce] = {
      deliveries: notes.map do |note|
        { note_id: note.id,
          location: { zone: "Europe/Paris", territory: "metropolitan_france", confirmed: true, reference: "Synthetic location" },
          eligibility: { confirmed: true, reference: "Synthetic fresh goods" },
          contract: { kind: "none", due_on: nil, confirmed: true, reference: "Synthetic contract" } }
      end,
      fiscal_year: { starts_on: "#{Time.current.in_time_zone('Paris').year}-01-01", confirmed: true,
        reference: "Synthetic fiscal year" },
      late_approval: nil
    }
    deadlines = BillingFreshProduceDueDate.call(deliveries: notes.map do |note|
      { note_id: note.id, delivered_on: note.delivered_at.in_time_zone("Paris").to_date, contract_due_on: :none }
    end)
    details[:payment][:due_on] = deadlines.due_on.iso8601
    details[:payment][:deadlines].each do |deadline|
      deadline[:latest_due_on] = deadlines.deadlines.find { |entry| entry.note_id == deadline[:note_id] }.due_on.iso8601
    end
    context(scenario) do
      BillingWorkflow.issue!(actor: scenario.fetch(:seller), draft_id: scenario.fetch(:draft).id,
        version_id: scenario.fetch(:version).id, request_key: key, legal_details: details)
    end
  end

  test "concurrent enqueue attempts reserve one job before queueing" do
    request = register_original
    gate = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gate.pop
          begin
            enqueue(request)
          rescue BillingEmailLab::Invalid
            :rejected
          end
        end
      end
    end
    2.times { gate << true }
    results = Timeout.timeout(15) { workers.map(&:value) }
    job = results.find { |result| result.is_a?(BillingResendDeliveryJob) }
    assert job
    assert_equal 1, results.count(:rejected)
    reservation = context { BillingEmailEnqueueReservation.find_by!(billing_email_delivery: request) }
    assert_equal job.job_id, reservation.job_uuid
    assert reservation.enqueue_reserved_at
    assert_nil reservation.started_at
    assert_equal 1, BillingResendDeliveryJob.queue_adapter.enqueued_jobs.count { |entry| entry["job_id"] == job.job_id }
  ensure
    workers&.each { |worker| worker.join(1) }
  end

  test "an uncertain enqueue does not permit another enqueue" do
    request = register_original
    adapter = BillingResendDeliveryJob.queue_adapter
    original_enqueue = adapter.method(:enqueue)
    replace_method(adapter, :enqueue, ->(job) { original_enqueue.call(job); raise IOError, "synthetic queue failure" }) do
      assert_raises(IOError) { enqueue(request) }
    end
    reservation = context { BillingEmailEnqueueReservation.find_by!(billing_email_delivery: request) }
    assert reservation.enqueue_reserved_at
    assert_nil reservation.started_at
    assert_equal 1, adapter.enqueued_jobs.count { |entry| entry["job_id"] == reservation.job_uuid }
    assert_raises(BillingEmailLab::Invalid) { enqueue(request) }
    assert_equal "pending", context { request.reload.status }
  end

  test "a historical request without a reservation cannot be enqueued or executed" do
    request = replace_method(BillingEmailEnqueueReservation, :create!, ->(**) { nil }) { register_original }
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    assert_nil context { BillingEmailEnqueueReservation.find_by(billing_email_delivery: request) }
    assert_raises(BillingEmailLab::Invalid) { enqueue(request) }
    assert_raises(BillingEmailLab::Invalid) do
      BillingResendDeliveryJob.perform_now(@scenario.fetch(:shop).id, request.id, authorization.id)
    end
    assert_equal "pending", context { request.reload.status }
  end

  test "another job identity or tenant cannot consume the reservation" do
    request = register_original
    job = enqueue(request)
    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    other = build_scenario(two_notes: false)
    wrong_tenant = BillingResendDeliveryJob.new(other.fetch(:shop).id, request.id, authorization.id)
    wrong_tenant.job_id = job.job_id
    assert_raises(BillingEmailLab::Invalid) { wrong_tenant.perform_now }
    assert_raises(BillingEmailLab::Invalid) do
      BillingResendDeliveryJob.perform_now(@scenario.fetch(:shop).id, request.id, authorization.id)
    end
    assert_nil context { BillingEmailEnqueueReservation.find_by!(billing_email_delivery: request).started_at }
    assert_equal "pending", context { request.reload.status }
  end

  test "a historical simulating request is reported without creating a reservation" do
    request = replace_method(BillingEmailEnqueueReservation, :create!, ->(**) { nil }) { register_original }
    context { request.update_columns(status: "simulating", attempted_at: 2.minutes.ago) }
    2.times { BillingIncidentMonitor.scan_suspected!(before: 1.minute.ago) }
    assert context { BillingIncident.open.exists?(billing_email_delivery: request, kind: "delivery_uncertain") }
    assert_equal 1, context { BillingDeliveryObservation.where(billing_email_delivery: request, kind: "delivery_uncertain").count }
    assert_nil context { BillingEmailEnqueueReservation.find_by(billing_email_delivery: request) }
    assert_equal "simulating", context { request.reload.status }
  end

  test "scheduled monitoring reports an old pending request without reservation and never retries it" do
    request = replace_method(BillingEmailEnqueueReservation, :create!, ->(**) { nil }) { register_original }
    created_at = request.created_at
    deliveries_before = ActionMailer::Base.deliveries.dup
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    Rails.logger.broadcast_to(logger)

    travel_to(created_at + 15.minutes - 1.second)
    BillingSuspectedDeliveryMonitorJob.perform_now
    refute context { BillingIncident.open.exists?(billing_email_delivery: request, kind: "delivery_uncertain") }

    travel_to(created_at + 15.minutes)
    2.times { BillingSuspectedDeliveryMonitorJob.perform_now }
    incident = context { BillingIncident.open.find_by!(billing_email_delivery: request, kind: "delivery_uncertain") }
    assert_equal 1, context { BillingDeliveryObservation.where(billing_email_delivery: request, kind: "delivery_uncertain").count }
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: incident.id).count
    assert_nil context { BillingEmailEnqueueReservation.find_by(billing_email_delivery: request) }
    assert_equal "pending", context { request.reload.status }
    assert_raises(BillingEmailLab::Invalid) { enqueue(request) }
    assert_empty BillingResendDeliveryJob.queue_adapter.enqueued_jobs
    assert_equal deliveries_before, ActionMailer::Base.deliveries
    assert_includes log.string, "billing_suspected_delivery_scan_completed at=#{Time.current.utc.iso8601(6)}"
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  test "scheduled monitoring propagates scan failures" do
    log = StringIO.new
    logger = ActiveSupport::Logger.new(log)
    Rails.logger.broadcast_to(logger)
    replace_method(BillingIncidentMonitor, :scan_suspected!, ->(**) { raise IOError, "synthetic scan failure" }) do
      assert_raises(IOError) { BillingSuspectedDeliveryMonitorJob.perform_now }
    end
    assert_not_includes log.string, "billing_suspected_delivery_scan_completed"
  ensure
    Rails.logger.stop_broadcasting_to(logger) if logger
  end

  test "the recurring monitor is absent outside the isolated TEST configuration" do
    previous = ENV["BILLING_ISOLATED_TEST"]
    configuration = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/recurring.yml"))
    task = configuration.fetch("test").fetch("billing_suspected_delivery_monitor")
    assert_equal "BillingSuspectedDeliveryMonitorJob", task.fetch("class")
    assert_equal "every 5 minutes", task.fetch("schedule")
    ENV["BILLING_ISOLATED_TEST"] = "0"
    configuration = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/recurring.yml"))
    refute configuration.fetch("test", {}).key?("billing_suspected_delivery_monitor")
  ensure
    ENV["BILLING_ISOLATED_TEST"] = previous
  end

  test "an old pending request with an unmarked reservation is not reported as missing one" do
    request = register_original
    travel_to(request.created_at + 16.minutes)
    BillingSuspectedDeliveryMonitorJob.perform_now

    refute context { BillingIncident.open.exists?(billing_email_delivery: request, kind: "delivery_uncertain") }
    assert_nil context { BillingEmailEnqueueReservation.find_by!(billing_email_delivery: request).enqueue_reserved_at }
  end

  test "a replay after an interruption before claim does not reach transport" do
    request = register_original
    job = enqueue(request)
    job.define_singleton_method(:claim) { |*| raise IOError, "synthetic interruption" }
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "real transport must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "replay must not send" }) do
        assert_raises(IOError) { job.perform_now }
        BillingResendDeliveryJob.deserialize(job.serialize).perform_now
      end
    end
    assert context { BillingEmailEnqueueReservation.find_by!(billing_email_delivery: request).started_at }
    assert_equal "pending", context { request.reload.status }
  end

  test "a replay after an uncertain transport does not invoke it again" do
    request = register_original
    job = enqueue(request)
    calls = 0
    deliveries_before = ActionMailer::Base.deliveries.dup
    replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "real transport must not run" }) do
      replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { calls += 1; raise IOError, "synthetic interruption" }) do
        assert_raises(IOError) { job.perform_now }
        BillingResendDeliveryJob.deserialize(job.serialize).perform_now
      end
    end
    assert_equal 1, calls
    assert_equal "simulating", context { request.reload.status }
    assert_equal deliveries_before, ActionMailer::Base.deliveries
  end

  test "a suspicious pending reservation is observed once without retrying an active worker" do
    request = register_original
    job = enqueue(request)
    before_claim = Queue.new
    release = Queue.new
    original = job.method(:claim)
    job.define_singleton_method(:claim) do |*arguments|
      before_claim << true
      release.pop
      original.call(*arguments)
    end
    worker = nil
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "uncertain request must not send" }) do
      worker = Thread.new { ActiveRecord::Base.connection_pool.with_connection { job.perform_now } }
      Timeout.timeout(10) { before_claim.pop }
      cutoff = Time.current
      2.times { BillingIncidentMonitor.scan_suspected!(before: cutoff) }
      incident = context { BillingIncident.open.find_by!(billing_email_delivery: request, kind: "delivery_uncertain") }
      assert_equal 1, context { BillingDeliveryObservation.where(billing_email_delivery: request, kind: "delivery_uncertain").count }
      assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: incident.id).count
      assert_raises(Pundit::NotAuthorizedError) do
        context do
          BillingDeliveryReconciliationWorkflow.decide!(actor: @seed_buyer, incident_id: incident.id,
            request_key: SecureRandom.uuid, outcome: "indeterminate", event_id: nil, evidence_reference: "", attested: true)
        end
      end
      assert_raises(BillingDeliveryReconciliationWorkflow::Invalid) do
        context do
          BillingDeliveryReconciliationWorkflow.decide!(actor: @scenario.fetch(:seller), incident_id: incident.id,
            request_key: SecureRandom.uuid, outcome: "not_sent", event_id: nil, evidence_reference: "", attested: true)
        end
      end
      decision = context do
        BillingDeliveryReconciliationWorkflow.decide!(actor: @scenario.fetch(:seller), incident_id: incident.id,
          request_key: SecureRandom.uuid, outcome: "indeterminate", event_id: nil, evidence_reference: "", attested: true)
      end
      assert_equal "indeterminate", decision.outcome
      assert_nil context { incident.reload.resolved_at }
      release << true
      Timeout.timeout(15) { worker.value }
    end
    assert_equal "pending", context { request.reload.status }
    assert_raises(BillingEmailLab::Invalid) { enqueue(request) }
  ensure
    release << true if release && worker&.alive?
    worker&.join(2)
  end

  test "suspicious scan requires an explicit past cutoff" do
    assert_raises(ArgumentError) { BillingIncidentMonitor.scan_suspected!(before: nil) }
    assert_raises(ArgumentError) { BillingIncidentMonitor.scan_suspected!(before: 1.day.from_now) }
  end
end

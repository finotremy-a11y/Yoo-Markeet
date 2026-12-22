require_relative "billing_resend_lab_test"

class BillingIncidentFixtures < BillingResendLabFixtures
  @billing_fixture_class = true

  def setup
    super
    queue_url = ENV["BILLING_ISOLATED_QUEUE_URL"]
    skip "Requires the isolated billing queue" if queue_url.blank?
    raise "Invalid isolated queue URL" unless queue_url.start_with?("postgresql:///isolated_billing_queue?host=/run/postgresql&")

    @previous_queue_config = SolidQueue::Record.connection_db_config
    SolidQueue::Record.establish_connection(queue_url)
    raise "Unexpected queue database" unless SolidQueue::Record.connection.select_value("SELECT current_database()") == "isolated_billing_queue"
  end

  def teardown
    SolidQueue::Record.establish_connection(@previous_queue_config) if @previous_queue_config
    super
  end
end

class BillingIncidentTest < BillingIncidentFixtures
  test "incident monitoring reports expiry once without changing the request or sending mail" do
    request = register_original
    mail = ActionMailer::Base.deliveries.dup
    travel_to Time.zone.local(2027, 6, 1, 12) do
      2.times { BillingIncidentMonitorJob.perform_now }
      incident = context { BillingIncident.find_by!(kind: "eligibility_expired", billing_email_delivery_id: request.id) }
      event = ServiceNotificationEvent.find_by!(billing_incident_id: incident.id)
      notice = PersonalNotification.find_by!(service_notification_event: event)
      assert_equal @scenario.fetch(:seller).id, notice.user_id
      assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: incident.id).count
      notice.mark_read!
      assert_nil context { incident.reload.resolved_at }
      assert_equal "pending", context { request.reload.status }
      BillingIncidentMonitorJob.perform_now
      assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: incident.id).count
      assert_equal mail, ActionMailer::Base.deliveries
    end
  end

  test "unattempted eligibility refusal remains reviewable without manufacturing a failed transport" do
    request = register_original
    today = Time.current.in_time_zone("Paris").to_date
    invoice_before = context { [ @invoice.reload.attributes, @issuer.reload.next_number, @original_file.verified_bytes! ] }
    incident = context do
      request.update_columns(eligibility: @eligibility.merge("review_on" => (today - 1).iso8601))
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: request)
    end
    error = nil
    replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "transport must not run" }) do
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
        error = assert_raises(BillingResendDeliveryJob::EligibilityBlocked) { run_job(request) }
        assert_equal "blocked", context { request.reload.status }
        assert_equal BillingEmailDelivery::ELIGIBILITY_REVIEW_BLOCKED, context { request.reload.last_error_code }
        assert_nil context { request.reload.attempted_at }
        blocked_attributes = context { request.reload.attributes }
        run_job(request)
        assert_equal blocked_attributes, context { request.reload.attributes }
      end
    end

    authorization = context { BillingExecutionAuthorization.find_by!(billing_email_delivery: request) }
    job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id, authorization.id)
    envelope = SolidQueue::Job.create!(class_name: job.class.name, queue_name: "billing_mail",
      active_job_id: job.job_id, arguments: job.serialize)
    SolidQueue::ReadyExecution.where(job_id: envelope.id).delete_all
    SolidQueue::FailedExecution.create!(job: envelope, exception: error)
    BillingIncidentMonitorJob.perform_now
    assert_empty context { BillingIncident.where(billing_email_delivery_id: request.id, kind: %w[job_failed delivery_uncertain]) }
    assert_empty context { BillingDeliveryObservation.where(billing_email_delivery_id: request.id) }

    digest = context { request.reload.recipient_digest }
    review = context do
      BillingEligibilityReviewSubmission.submit!(actor: @scenario.fetch(:seller), incident_id: incident.id,
        request_key: SecureRandom.uuid, declaration: @eligibility, recipient_digest: digest)
    end
    decision = context do
      BillingEligibilityDecisionWorkflow.decide!(actor: @scenario.fetch(:seller), incident_id: incident.id, review_id: review.id,
        request_key: SecureRandom.uuid, outcome: "approved", evidence_obtained_on: today.iso8601,
        accounting_evidence_reference: "SYNTHETIC ACCOUNTANT CONFIRMATION", accounting_confirmed_on: today.iso8601,
        evidence_expires_on: (today + 10).iso8601, attested: true, recipient_digest: digest)
    end
    assert_equal decision.decided_at, context { incident.reload.resolved_at }
    assert_equal "blocked", context { request.reload.status }
    BillingIncidentMonitorJob.perform_now
    assert_empty context { BillingIncident.where(billing_email_delivery_id: request.id, kind: %w[job_failed delivery_uncertain]) }
    assert_equal [ authorization.id ], context { BillingExecutionAuthorization.where(billing_document: @invoice).pluck(:id) }
    successor = context do
      BillingExecutionWorkflow.register_retry!(actor: @scenario.fetch(:seller), predecessor_id: request.id,
        request_key: SecureRandom.uuid, eligibility: @eligibility, recipient_confirmed: true, recipient_digest: digest)
    end
    assert_equal "pending", successor.status
    assert_nil successor.attempted_at
    assert_empty context { BillingDeliveryReconciliation.where(billing_email_delivery: request).to_a }
    assert_equal invoice_before, context { [ @invoice.reload.attributes, @issuer.reload.next_number, @original_file.verified_bytes! ] }

    failure_job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id, authorization.id)
    failure_envelope = SolidQueue::Job.create!(class_name: failure_job.class.name, queue_name: "billing_mail",
      active_job_id: failure_job.job_id, arguments: failure_job.serialize)
    SolidQueue::ReadyExecution.where(job_id: failure_envelope.id).delete_all
    SolidQueue::FailedExecution.create!(job: failure_envelope, error: { "exception_class" => "IOError" })
    BillingIncidentMonitorJob.perform_now
    assert context { BillingIncident.open.exists?(billing_email_delivery_id: request.id, kind: "job_failed") }
  end

  test "an additional transport incident prevents an unattempted eligibility review" do
    request = register_original
    today = Time.current.in_time_zone("Paris").to_date
    incident = context do
      request.update_columns(eligibility: @eligibility.merge("review_on" => (today - 1).iso8601))
      BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: request)
    end
    assert_raises(BillingResendDeliveryJob::EligibilityBlocked) { run_job(request) }
    context { BillingIncident.record_delivery!(kind: "job_failed", delivery: request) }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) do
      context do
        BillingEligibilityReviewSubmission.submit!(actor: @scenario.fetch(:seller), incident_id: incident.id,
          request_key: SecureRandom.uuid, declaration: @eligibility, recipient_digest: request.recipient_digest)
      end
    end
    assert_nil context { incident.reload.resolved_at }
    assert_equal "blocked", context { request.reload.status }
  end

  test "incident monitoring uses established failed queue executions without retrying" do
    request = register_original
    context { request.update!(status: "simulating", attempted_at: Time.current) }
    job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id)
    envelope = SolidQueue::Job.create!(class_name: job.class.name, queue_name: "billing_mail",
      active_job_id: job.job_id, arguments: job.serialize)
    SolidQueue::ReadyExecution.where(job_id: envelope.id).delete_all
    SolidQueue::FailedExecution.create!(job: envelope, error: { "exception_class" => "IOError" })

    2.times { BillingIncidentMonitorJob.perform_now }
    incidents = context { BillingIncident.where(billing_email_delivery_id: request.id).order(:kind).pluck(:kind) }
    assert_equal %w[delivery_uncertain job_failed], incidents
    assert_equal "simulating", context { request.reload.status }
    assert SolidQueue::FailedExecution.exists?(job_id: envelope.id)
    assert_equal 0, SolidQueue::ReadyExecution.where(job_id: envelope.id).count
  end

  test "incident monitoring reports a simulated unknown without a queue failure" do
    request = register_email
    simulate_email(request, outcome: "unknown")
    2.times { BillingIncidentMonitorJob.perform_now }
    incident = context { BillingIncident.find_by!(kind: "delivery_uncertain", billing_email_delivery_id: request.id) }
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: incident.id).count
    assert_equal "simulated_unknown", context { request.reload.status }
    assert context { request.reconciliation_required? }
  end

  test "incident monitoring attributes authorized jobs to the delivery rather than the authorization" do
    request = register_original
    context { request.update!(status: "simulating", attempted_at: Time.current) }
    job = BillingResendDeliveryJob.new(@scenario.fetch(:shop).id, request.id, request.id + 100_000)
    envelope = SolidQueue::Job.create!(class_name: job.class.name, queue_name: "billing_mail",
      active_job_id: job.job_id, arguments: job.serialize)
    SolidQueue::ReadyExecution.where(job_id: envelope.id).delete_all
    SolidQueue::FailedExecution.create!(job: envelope, error: { "exception_class" => "IOError" })

    BillingIncidentMonitorJob.perform_now
    assert context { BillingIncident.open.exists?(kind: "job_failed", billing_email_delivery_id: request.id) }
  end

  test "incident inbox displays provider observations as distinct french labels" do
    request = register_original
    context { request.update!(status: "simulating", attempted_at: Time.current) }
    receive_event(request, type: "email.delivered")
    receive_event(request, type: "email.opened")
    context { request.update!(status: "simulated_unknown") }
    BillingIncidentMonitorJob.perform_now

    client = ActionDispatch::Integration::Session.new(Rails.application)
    cookie_jar = ActionDispatch::TestRequest.create.cookie_jar
    cookie_jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = cookie_jar[:session_id]
    client.get Rails.application.routes.url_helpers.personal_notifications_path
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("personal_notifications.billing_provider_events.delivered")
    assert_includes client.response.body, I18n.t("personal_notifications.billing_provider_events.opened")
    assert_not_includes client.response.body, "email.delivered"
    assert_equal "simulated_unknown", context { request.reload.status }
  end

  test "incident monitoring reports a blocked job without invoking the transport" do
    request = register_original
    context { @contact.update!(archived_at: Time.current) }
    replace_method(BillingResendTransport, :enabled?, -> { true }) do
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "transport must not run" }) do
        assert_raises(BillingResendDeliveryJob::Blocked) { run_job(request) }
      end
    end
    BillingIncidentMonitorJob.perform_now
    assert context { BillingIncident.open.exists?(kind: "job_failed", billing_email_delivery_id: request.id) }
    assert_equal "blocked", context { request.reload.status }
  end

  test "invalid review dates are reported without preventing other shops from being scanned" do
    request = register_original
    other = build_scenario(two_notes: false)
    issue(other)
    [ @eligibility.except("review_on"), @eligibility.merge("review_on" => "2027-02-30") ].each do |invalid|
      context { request.update_columns(eligibility: invalid) }
      assert_raises(BillingEmailLab::Invalid) { BillingIncidentMonitorJob.perform_now }
      assert context(other) { BillingIncident.open.exists?(kind: "accounting_closure_unknown") }
    end
  ensure
    context { request.update_columns(eligibility: @eligibility) } if request
  end

  test "failed jobs with invalid or cross shop arguments are not attributed" do
    request = register_original
    other = build_scenario(two_notes: false)
    [ [ other.fetch(:shop).id, request.id ], [ "invalid", request.id ] ].each do |arguments|
      job = BillingResendDeliveryJob.new(*arguments)
      envelope = SolidQueue::Job.create!(class_name: job.class.name, queue_name: "billing_mail",
        active_job_id: job.job_id, arguments: job.serialize)
      SolidQueue::ReadyExecution.where(job_id: envelope.id).delete_all
      SolidQueue::FailedExecution.create!(job: envelope, error: { "exception_class" => "IOError" })
    end
    BillingIncidentMonitorJob.perform_now
    assert_empty context { BillingIncident.where(billing_email_delivery_id: request.id).to_a }
    assert_empty context(other) { BillingIncident.where(billing_email_delivery_id: request.id).to_a }
  end

  test "concurrent incident detections create a single notification" do
    request = register_original
    shop = @scenario.fetch(:shop)
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActsAsTenant.with_tenant(shop) do
            delivery = BillingEmailDelivery.find(request.id)
            BillingIncident.record_delivery!(kind: "eligibility_expired", delivery:)
          end
        end
      end
    end
    threads.each(&:value)
    incidents = context { BillingIncident.open.where(kind: "eligibility_expired", billing_email_delivery_id: request.id) }
    assert_equal 1, incidents.count
    assert_equal 1, ServiceNotificationEvent.where(billing_incident_id: incidents.sole.id).count
  end

  test "accounting incident resolves only when existing status becomes known and recurs" do
    BillingIncidentMonitorJob.perform_now
    incident = context { BillingIncident.find_by!(kind: "accounting_closure_unknown") }
    period = context do
      BillingAccountingPeriod.create!(shop: @scenario.fetch(:shop), billing_issuer: @issuer,
        starts_on: @invoice.issued_on.beginning_of_year)
    end
    BillingIncidentMonitorJob.perform_now
    assert_nil context { incident.reload.resolved_at }
    context do
      period.update!(closed_on: @invoice.issued_on.end_of_year, confirmed_at: Time.current,
        confirmed_by_id: @scenario.fetch(:seller).id, evidence_reference: "SYNTHETIC", change_reason: "Synthetic close")
    end
    BillingIncidentMonitorJob.perform_now
    assert context { incident.reload.resolved_at? }
    context do
      BillingAccountingPeriod.create!(shop: @scenario.fetch(:shop), billing_issuer: @issuer,
        starts_on: @invoice.issued_on)
    end
    BillingIncidentMonitorJob.perform_now
    assert_equal 2, context { BillingIncident.where(kind: "accounting_closure_unknown").count }
    assert_equal 1, context { BillingIncident.open.where(kind: "accounting_closure_unknown").count }
  end

  test "a shared issuer produces separate incidents for each shop" do
    other = build_scenario(two_notes: false)
    issue(other)
    BillingIncidentMonitorJob.perform_now
    shops = [ @scenario, other ]
    shops.each do |scenario|
      incident = context(scenario) { BillingIncident.open.find_by!(kind: "accounting_closure_unknown") }
      assert_equal scenario.fetch(:shop).id, incident.shop_id
      assert ServiceNotificationEvent.exists?(billing_incident_id: incident.id, user: scenario.fetch(:seller))
    end
    context do
      BillingAccountingPeriod.create!(shop: @scenario.fetch(:shop), billing_issuer: @issuer,
        starts_on: @invoice.issued_on.beginning_of_year, closed_on: @invoice.issued_on.end_of_year,
        confirmed_at: Time.current, confirmed_by_id: @scenario.fetch(:seller).id,
        evidence_reference: "SYNTHETIC", change_reason: "Synthetic close")
    end
    BillingIncidentMonitorJob.perform_now
    shops.each { |scenario| assert context(scenario) { BillingIncident.where(kind: "accounting_closure_unknown").sole.resolved_at? } }
  end

  test "accounting verification holds issuer and period locks until the scan commits" do
    period = context do
      BillingAccountingPeriod.create!(shop: @scenario.fetch(:shop), billing_issuer: @issuer,
        starts_on: @invoice.issued_on.beginning_of_year, closed_on: @invoice.issued_on.end_of_year,
        confirmed_at: Time.current, confirmed_by_id: @scenario.fetch(:seller).id,
        evidence_reference: "SYNTHETIC", change_reason: "Synthetic close")
    end
    original = BillingAccountingPeriodStatus.method(:for_periods)
    issuer_id = @issuer.id
    entered = Queue.new
    release = Queue.new
    scanner = nil
    replacement = lambda do |**arguments|
      if !Thread.current[:accounting_lock_probed] && arguments.fetch(:periods).any? { |item| item.billing_issuer_id == issuer_id }
        Thread.current[:accounting_lock_probed] = true
        entered << true
        release.pop
      end
      original.call(**arguments)
    end
    replace_method(BillingAccountingPeriodStatus, :for_periods, replacement) do
      scanner = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { BillingIncidentMonitorJob.perform_now }
      end
      Timeout.timeout(10) { entered.pop }
      assert_raises(ActiveRecord::LockWaitTimeout) do
        context { BillingIssuer.lock("FOR UPDATE NOWAIT").find(@issuer.id) }
      end
      assert_raises(ActiveRecord::LockWaitTimeout) do
        context { BillingAccountingPeriod.lock("FOR UPDATE NOWAIT").find(period.id) }
      end
    ensure
      release << true if scanner
      scanner&.value
    end
  end

  test "incident monitoring refuses to run outside the existing guard" do
    Rails.configuration.x.billing_enabled = false
    assert_raises(BillingIncidentMonitor::Unavailable) { BillingIncidentMonitorJob.perform_now }
    assert_raises(BillingIncident::Unavailable) do
      context { BillingIncident.record_issuer!(shop: @scenario.fetch(:shop), issuer_id: @issuer.id) }
    end
  end
end

require_relative "billing_resend_lab_test"

class BillingEligibilityDecisionWorkflowTest < BillingResendLabFixtures
  def setup
    super
    @delivery = register_original
    @today = Time.current.in_time_zone("Paris").to_date
    context do
      @delivery.update_columns(eligibility: @eligibility.merge("review_on" => (@today - 1).iso8601))
      @incident = BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: @delivery)
      @review = BillingEligibilityReviewSubmission.submit!(actor: @scenario.fetch(:seller), incident_id: @incident.id,
        request_key: SecureRandom.uuid, declaration: @eligibility, recipient_digest: Digest::SHA256.hexdigest(@contact.reload.email_address))
    end
    @decision_values = { outcome: "approved", evidence_obtained_on: @today.iso8601,
      accounting_evidence_reference: "SYNTHETIC ACCOUNTANT CONFIRMATION", accounting_confirmed_on: @today.iso8601,
      evidence_expires_on: (@today + 10).iso8601, attested: true }
  end

  def decide(key: SecureRandom.uuid, values: @decision_values, scenario: @scenario, review: @review, incident: @incident)
    context(scenario) do
      BillingEligibilityDecisionWorkflow.decide!(actor: scenario.fetch(:seller), incident_id: incident.id,
        review_id: review.id, request_key: key, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address), **values)
    end
  end

  test "decision workflow resolves atomically and old job never receives the new declaration" do
    delivery_before = context { @delivery.reload.attributes }
    key = SecureRandom.uuid
    mail = ActionMailer::Base.deliveries.dup
    decision = decide(key:)
    assert_equal decision.id, decide(key:).id
    assert_raises(BillingEligibilityDecisionWorkflow::Invalid) do
      decide(key:, values: @decision_values.merge(accounting_evidence_reference: "DIFFERENT"))
    end
    incident = context { @incident.reload }
    assert_equal decision.decided_at, incident.resolved_at
    assert_equal decision.actor_id, incident.resolved_by_id
    assert_equal @review.id, decision.billing_eligibility_review_id
    assert_equal delivery_before, context { @delivery.reload.attributes }
    assert_equal mail, ActionMailer::Base.deliveries
    replace_method(BillingResendTransport, :enabled?, -> { true }) do
      replace_method(BillingResendTransport, :deliver!, ->(**) { flunk "old job must not send" }) do
        replace_method(BillingLocalSimulationTransport, :perform!, ->(**) { flunk "old job must not be simulated" }) do
          assert_raises(BillingResendDeliveryJob::EligibilityBlocked) { run_job(@delivery) }
          assert_equal "blocked", context { @delivery.reload.status }
          assert_nil context { @delivery.reload.attempted_at }
          blocked_attributes = context { @delivery.reload.attributes }
          run_job(@delivery)
          assert_equal blocked_attributes, context { @delivery.reload.attributes }
        end
      end
    end
    assert_equal "blocked", context { @delivery.reload.status }
    assert_equal delivery_before.fetch("eligibility"), context { @delivery.reload.eligibility }
  end

  test "decision workflow rejects missing stale or unconfirmed evidence and leaves incidents open" do
    invalid = [
      { accounting_evidence_reference: "" }, { accounting_confirmed_on: "" }, { attested: false },
      { evidence_obtained_on: (@today + 1).iso8601 }, { accounting_confirmed_on: (@today + 1).iso8601 },
      { evidence_expires_on: @today.iso8601 }, { evidence_obtained_on: "2026-02-30" }
    ]
    invalid.each do |changes|
      assert_raises(BillingEligibilityDecisionWorkflow::Invalid) { decide(values: @decision_values.merge(changes)) }
    end
    assert_nil context { @incident.reload.resolved_at }
    assert_equal 0, context { BillingEligibilityDecision.count }
    result = decide(values: @decision_values.merge(outcome: "rejected", accounting_evidence_reference: "",
      accounting_confirmed_on: ""))
    assert_equal "rejected", result.outcome
    assert_nil context { @incident.reload.resolved_at }
  end

  test "decision workflow rechecks declaration expiry and revoked session" do
    travel_to Time.zone.local(2027, 6, 1, 12) do
      @scenario.fetch(:session).update_columns(created_at: Time.current)
      assert_raises(BillingEligibilityDecisionWorkflow::Invalid) do
        decide(values: @decision_values.merge(evidence_expires_on: ""))
      end
    end
    @scenario.fetch(:session).update_columns(selected_shop_id: nil, shop_context_version: 2)
    assert_raises(Pundit::NotAuthorizedError) { decide }
    assert_nil context { @incident.reload.resolved_at }
  end

  test "decision workflow denies staff even with source permissions" do
    staff = User.create!(email_address: "decision-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(shop: @scenario.fetch(:shop), permission:, granted_by: @scenario.fetch(:seller),
          granted_at: Time.current)
      end
    end
    assert_raises(Pundit::NotAuthorizedError) { decide(scenario: @scenario.merge(seller: staff, session:)) }
    assert_nil context { @incident.reload.resolved_at }
  end

  test "decision workflow rolls back its trace when incident resolution fails" do
    fail_resolution = ->(incident) { raise BillingEligibilityDecisionWorkflow::Invalid if incident.resolved_at? }
    BillingIncident.set_callback(:update, :before, fail_resolution)
    begin
      assert_raises(BillingEligibilityDecisionWorkflow::Invalid) { decide }
    ensure
      BillingIncident.skip_callback(:update, :before, fail_resolution)
    end
    assert_nil context { @incident.reload.resolved_at }
    assert_equal 0, context { BillingEligibilityDecision.count }
  end

  test "decision workflow denies revoked owners and allows a current owner without rewriting history" do
    old_owner = @scenario.fetch(:seller)
    shop = @scenario.fetch(:shop)
    owner = User.create!(email_address: "decision-owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    shop.update!(user: owner)
    session = owner.sessions.create!(selected_shop_id: shop.id, shop_context_version: 1)
    assert_raises(Pundit::NotAuthorizedError) { decide }
    decision = decide(scenario: @scenario.merge(seller: owner, session:))
    assert_equal owner.id, decision.actor_id
    assert_equal old_owner.id, context { @review.reload.actor_id }
    assert_equal old_owner.id, context { @delivery.reload.actor_id }
  end

  test "decision workflow rejects stale declarations different shops and closed guards" do
    newer = context do
      BillingEligibilityReviewSubmission.submit!(actor: @scenario.fetch(:seller), incident_id: @incident.id,
        request_key: SecureRandom.uuid, declaration: @eligibility.merge("evidence" => "NEW SYNTHETIC REFERENCE"),
        recipient_digest: Digest::SHA256.hexdigest(@contact.reload.email_address))
    end
    assert_raises(BillingEligibilityDecisionWorkflow::Invalid) { decide }
    other = build_scenario(two_notes: false)
    assert_raises(ActiveRecord::RecordNotFound) { decide(scenario: other, review: newer) }
    Rails.configuration.x.billing_mail_lab_enabled = false
    assert_raises(BillingEmailLab::Unavailable) { decide(review: newer) }
    assert_nil context { @incident.reload.resolved_at }
  end

  test "decision workflow serializes concurrent idempotent and conflicting submissions" do
    key = SecureRandom.uuid
    start = Queue.new
    threads = 2.times.map do
      Thread.new { ActiveRecord::Base.connection_pool.with_connection { start.pop; decide(key:) } }
    end
    2.times { start << true }
    assert_equal 1, Timeout.timeout(15) { threads.map(&:value).map(&:id).uniq.size }
    assert_equal 1, context { BillingEligibilityDecision.count }
  end

  test "decision workflow rejects concurrent conflicting use of a key" do
    key = SecureRandom.uuid
    start = Queue.new
    threads = %w[FIRST SECOND].map do |reference|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            decide(key:, values: @decision_values.merge(outcome: "rejected", accounting_evidence_reference: reference))
          rescue BillingEligibilityDecisionWorkflow::Invalid
            :rejected_key
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { threads.map(&:value) }
    assert_equal 1, results.count(:rejected_key)
    assert_equal 1, results.count { |value| value.is_a?(BillingEligibilityDecision) }
    assert_nil context { @incident.reload.resolved_at }
  end

  test "decision workflow refuses a delivery claimed while waiting for its lock" do
    entered = Queue.new
    backend = Queue.new
    release = Queue.new
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        context do
          BillingEmailDelivery.transaction do
            delivery = BillingEmailDelivery.lock.find(@delivery.id)
            entered << true
            release.pop
            delivery.update!(status: "simulating", attempted_at: Time.current)
          end
        end
      end
    end
    Timeout.timeout(10) { entered.pop }
    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        backend << ActiveRecord::Base.connection.raw_connection.backend_pid
        assert_raises(BillingEligibilityDecisionWorkflow::Invalid) { decide }
      end
    end
    pid = Timeout.timeout(10) { backend.pop }
    Timeout.timeout(10) do
      sleep 0.01 until ActiveRecord::Base.connection.raw_connection.exec_params(
        "SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [ pid ]).getvalue(0, 0) == "Lock"
    end
    release << true
    Timeout.timeout(15) { [ holder.value, worker.value ] }
    assert_nil context { @incident.reload.resolved_at }
    assert_equal 0, context { BillingEligibilityDecision.count }
  ensure
    release << true if release && holder&.alive?
    holder&.join(2)
    worker&.join(2)
  end

  test "decision workflow records immutable rows linked to the exact incident and shop" do
    other_incident = context { BillingIncident.record_delivery!(kind: "job_failed", delivery: @delivery) }
    decision = decide
    assert_raises(ActiveRecord::StatementInvalid) { context { decision.update_columns(outcome: "rejected") } }
    assert_raises(ActiveRecord::StatementInvalid) { context { BillingEligibilityDecision.where(id: decision.id).delete_all } }
    assert_raises(ActiveRecord::InvalidForeignKey) do
      context do
        BillingEligibilityDecision.insert_all!([ decision.attributes.except("id").merge(
          "request_key" => SecureRandom.uuid, "billing_incident_id" => other_incident.id) ])
      end
    end
    assert_equal "approved", context { decision.reload.outcome }
  end

  test "decision workflow form enforces confirmation and does not expose evidence in parameter logs" do
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = jar[:session_id]
    routes = Rails.application.routes.url_helpers
    path = routes.new_seller_billing_incident_eligibility_review_decision_path(@incident, @review)
    client.get(path)
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("billing_eligibility_decisions.notice")
    assert_includes client.response.body, @eligibility.fetch("evidence")
    assert_includes client.response.headers["Cache-Control"], "no-store"
    form = Nokogiri::HTML(client.response.body).at_css("form[action='#{routes.seller_billing_incident_eligibility_review_decision_path(@incident, @review)}']")
    assert_equal 6, form.css("label").size
    fields = @decision_values.transform_values(&:to_s).stringify_keys.merge("request_key" => SecureRandom.uuid,
      "recipient_digest" => Digest::SHA256.hexdigest(@contact.email_address))
    params = { shop_context_version: 1, billing_eligibility_decision: fields.merge("accounting_confirmed_on" => "") }
    client.post(routes.seller_billing_incident_eligibility_review_decision_path(@incident, @review), params:)
    assert_equal 422, client.response.status
    assert_nil context { @incident.reload.resolved_at }
    params[:billing_eligibility_decision] = fields
    client.post(routes.seller_billing_incident_eligibility_review_decision_path(@incident, @review), params:)
    assert_equal 302, client.response.status
    assert context { @incident.reload.resolved_at? }
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      .filter("accounting_evidence_reference" => @decision_values[:accounting_evidence_reference])
    assert_equal "[FILTERED]", filtered.fetch("accounting_evidence_reference")
  end

  test "decision workflow routes are registered for owners in test only" do
    audit = AccessRegistry.audit(Rails.application.routes.routes)
    assert_empty audit[:unregistered]
    assert_empty audit[:stale]
    assert_empty audit[:retargeted]
    entries = AccessRegistry.entries.values.select { |entry| entry.to.start_with?("seller/billing_eligibility_decisions#") }
    assert_equal 2, entries.size
    assert entries.all?(&:seller_owner_only?)
    assert entries.all? { |entry| entry.applies_to?("test") && !entry.applies_to?("production") }
  end
end

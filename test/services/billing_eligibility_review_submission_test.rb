require_relative "billing_email_lab_test"

class BillingEligibilityReviewSubmissionTest < BillingEmailLabFixtures
  def setup
    super
    @delivery = register_email
    context do
      @delivery.update_columns(eligibility: @eligibility.merge("review_on" => "2026-01-01"))
      @incident = BillingIncident.record_delivery!(kind: "eligibility_expired", delivery: @delivery)
    end
  end

  def submit_review(key: SecureRandom.uuid, declaration: @eligibility, incident: @incident, scenario: @scenario)
    context(scenario) do
      BillingEligibilityReviewSubmission.submit!(actor: scenario.fetch(:seller), incident_id: incident.id,
        request_key: key, declaration:, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address))
    end
  end

  test "review submission records a declaration without resolving or changing a delivery and supports safe replay" do
    key = SecureRandom.uuid
    before_delivery = context { @delivery.reload.attributes }
    before_invoice = context { @invoice.reload.attributes }
    mail = ActionMailer::Base.deliveries.dup
    review = submit_review(key:)
    assert_equal review.id, submit_review(key:).id
    assert_raises(BillingEligibilityReviewSubmission::Invalid) do
      submit_review(key:, declaration: @eligibility.merge("evidence" => "Different synthetic reference"))
    end
    context { @incident.update!(resolved_at: Time.current, resolution_reason: "Synthetic resolution") }
    assert_equal review.id, submit_review(key:).id
    assert_equal before_delivery, context { @delivery.reload.attributes }
    assert_equal before_invoice, context { @invoice.reload.attributes }
    assert_equal mail, ActionMailer::Base.deliveries
    assert_equal 1, context { BillingEligibilityReview.count }
  end

  test "review submission accepts the current owner after transfer and keeps historical authorship" do
    former_owner = @scenario.fetch(:seller)
    shop = @scenario.fetch(:shop)
    owner = User.create!(email_address: "review-owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current, seller: true)
    shop.update!(user: owner)
    session = owner.sessions.create!(selected_shop_id: shop.id, shop_context_version: 1)
    successor = @scenario.merge(seller: owner, session:)
    review = submit_review(scenario: successor)
    assert_equal owner.id, review.actor_id
    assert_equal former_owner.id, context { @delivery.reload.actor_id }
    assert_nil context { @incident.reload.resolved_at }
    assert_raises(Pundit::NotAuthorizedError) { submit_review }
  end

  test "review submission rejects another shop a revoked session and closed guards" do
    other = build_scenario(two_notes: false)
    assert_raises(ActiveRecord::RecordNotFound) { submit_review(scenario: other) }
    @scenario.fetch(:session).update_columns(selected_shop_id: nil, shop_context_version: 2)
    assert_raises(Pundit::NotAuthorizedError) { submit_review }
    Rails.configuration.x.billing_mail_lab_enabled = false
    assert_raises(BillingEmailLab::Unavailable) { submit_review }
    assert_equal 0, context { BillingEligibilityReview.count }
  end

  test "review submission denies a collaborator even with billing source permissions" do
    staff = User.create!(email_address: "review-staff-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @scenario.fetch(:shop).id, shop_context_version: 1)
    context do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[professional_customers invoice_drafts deliveries].each do |permission|
        membership.permissions.create!(shop: @scenario.fetch(:shop), permission:, granted_by: @scenario.fetch(:seller),
          granted_at: Time.current)
      end
    end
    assert_raises(Pundit::NotAuthorizedError) { submit_review(scenario: @scenario.merge(seller: staff, session:)) }
    assert_equal 0, context { BillingEligibilityReview.count }
  end

  test "review submission rejects stale incidents attempted deliveries and invalid declarations" do
    [ @eligibility.merge("review_on" => "2026-02-30"), @eligibility.merge("consent" => false),
      @eligibility.merge("evidence" => ""), @eligibility.merge("review_on" => "2027-09-01") ].each do |data|
      assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_review(declaration: data) }
    end
    context { @delivery.update_columns(eligibility: @eligibility) }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_review }
    context { @delivery.update_columns(eligibility: @eligibility.merge("review_on" => "2026-01-01"), attempted_at: Time.current) }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_review }
    context { @delivery.update_columns(attempted_at: nil); @incident.update!(resolved_at: Time.current, resolution_reason: "Synthetic resolution") }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_review }
    unrelated = context { BillingIncident.record_delivery!(kind: "job_failed", delivery: @delivery) }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_review(incident: unrelated) }
    assert_equal 0, context { BillingEligibilityReview.count }
  end

  test "review submission serializes identical and conflicting concurrent keys" do
    key = SecureRandom.uuid
    threads = 2.times.map do
      Thread.new { ActiveRecord::Base.connection_pool.with_connection { submit_review(key:) } }
    end
    assert_equal 1, threads.map(&:value).map(&:id).uniq.size
    assert_equal 1, context { BillingEligibilityReview.count }
    assert_raises(BillingEligibilityReviewSubmission::Invalid) do
      submit_review(key:, declaration: @eligibility.merge("evidence" => "Other reference"))
    end
    conflict_key = SecureRandom.uuid
    start = Queue.new
    conflicting = [ @eligibility, @eligibility.merge("evidence" => "Concurrent alternate") ].map do |declaration|
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          start.pop
          begin
            submit_review(key: conflict_key, declaration:)
          rescue BillingEligibilityReviewSubmission::Invalid
            :rejected
          end
        end
      end
    end
    2.times { start << true }
    results = Timeout.timeout(15) { conflicting.map(&:value) }
    assert_equal 1, results.count(:rejected)
    assert_equal 1, results.count { |result| result.is_a?(BillingEligibilityReview) }
    assert_equal 2, context { BillingEligibilityReview.count }
  end

  test "review submission rechecks incident state after waiting for its lock" do
    entered = Queue.new
    backend = Queue.new
    release = Queue.new
    lock_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        context do
          BillingIncident.transaction do
            incident = BillingIncident.lock.find(@incident.id)
            entered << true
            release.pop
            incident.update!(resolved_at: Time.current, resolution_reason: "Synthetic resolution")
          end
        end
      end
    end
    Timeout.timeout(10) { entered.pop }
    submit_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        backend << ActiveRecord::Base.connection.raw_connection.backend_pid
        assert_raises(BillingEligibilityReviewSubmission::Invalid) { submit_review }
      end
    end
    pid = Timeout.timeout(10) { backend.pop }
    Timeout.timeout(10) do
      sleep 0.01 until ActiveRecord::Base.connection.raw_connection.exec_params(
        "SELECT wait_event_type FROM pg_stat_activity WHERE pid = $1", [ pid ]).getvalue(0, 0) == "Lock"
    end
    release << true
    Timeout.timeout(15) { [ lock_thread.value, submit_thread.value ] }
    assert_equal 0, context { BillingEligibilityReview.count }
  ensure
    release << true if release && lock_thread&.alive?
    lock_thread&.join(2)
    submit_thread&.join(2)
  end

  test "review submission retains immutable records at database level" do
    review = submit_review
    assert_raises(ActiveRecord::StatementInvalid) { context { review.update_columns(declaration: {}) } }
    assert_raises(ActiveRecord::StatementInvalid) { context { BillingEligibilityReview.where(id: review.id).delete_all } }
    assert_equal @eligibility, context { review.reload.declaration }
  end

  test "review submission form validates input and protects the evidence reference" do
    client = ActionDispatch::Integration::Session.new(Rails.application)
    jar = ActionDispatch::TestRequest.create.cookie_jar
    jar.signed[:session_id] = @scenario.fetch(:session).id
    client.cookies["session_id"] = jar[:session_id]
    path = Rails.application.routes.url_helpers.new_seller_billing_incident_eligibility_review_path(@incident)
    client.get(path)
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("billing_eligibility_reviews.notice")
    assert_includes client.response.headers["Cache-Control"], "no-store"
    form = Nokogiri::HTML(client.response.body).at_css("form[action='#{Rails.application.routes.url_helpers.seller_billing_incident_eligibility_reviews_path(@incident)}']")
    assert_equal 9, form.css("select[required], input[required]").size
    assert_equal 9, form.css("label").size
    client.get(Rails.application.routes.url_helpers.personal_notifications_path)
    assert_equal 200, client.response.status
    assert_includes client.response.body, I18n.t("billing_eligibility_reviews.open")
    post_path = Rails.application.routes.url_helpers.seller_billing_incident_eligibility_reviews_path(@incident)
    fields = @eligibility.transform_values(&:to_s)
    params = { shop_context_version: 1, billing_eligibility_review: {
      request_key: SecureRandom.uuid, recipient_digest: Digest::SHA256.hexdigest(@contact.email_address),
      declaration: fields.merge("review_on" => "2027-09-01") } }
    client.post(post_path, params:)
    assert_equal 422, client.response.status
    assert_includes client.response.body, fields.fetch("evidence")
    params[:billing_eligibility_review][:declaration] = fields
    client.post(post_path, params:)
    assert_equal 302, client.response.status
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      .filter("billing_eligibility_review" => { "declaration" => fields })
    assert_equal "[FILTERED]", filtered.fetch("billing_eligibility_review").fetch("declaration")
    Rails.configuration.x.billing_mail_lab_enabled = false
    client.get(path)
    assert_equal 404, client.response.status
    client.get(Rails.application.routes.url_helpers.personal_notifications_path)
    assert_not_includes client.response.body, I18n.t("billing_eligibility_reviews.open")
  end

  test "review submission routes have explicit owner only registry entries" do
    audit = AccessRegistry.audit(Rails.application.routes.routes)
    assert_empty audit[:unregistered]
    assert_empty audit[:stale]
    assert_empty audit[:retargeted]
    entries = AccessRegistry.entries.values.select { |entry| entry.to.start_with?("seller/billing_eligibility_reviews#") }
    assert_equal 2, entries.size
    assert entries.all?(&:seller_owner_only?)
    assert entries.all? { |entry| entry.applies_to?("test") && !entry.applies_to?("production") }
  end
end

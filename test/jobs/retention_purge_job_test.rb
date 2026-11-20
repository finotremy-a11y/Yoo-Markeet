require "test_helper"

class RetentionPurgeJobTest < ActiveJob::TestCase
  setup do
    @now = Time.zone.local(2027, 6, 15, 4, 0, 0)
    @admin = users(:two)
  end

  teardown do
    Current.reset
  end

  test "central policy covers every matrix line with the approved durations" do
    assert_equal (1..15).to_a, RetentionPolicy.rules.map(&:matrix_line).uniq.sort
    assert_equal 12, RetentionPolicy.for("seller_application_rejected").duration_months
    assert_equal 12, RetentionPolicy.for("security_events").duration_months
    assert_equal 12, RetentionPolicy.for("account_assistance_requests").duration_months
    assert_equal 36, RetentionPolicy.for("platform_admin_access_logs").duration_months
    assert_equal 60, RetentionPolicy.for("seller_application_accepted").duration_months
    assert_equal "active", RetentionPolicy.for("orders").status
    assert_equal 120, RetentionPolicy.for("order_payment_records").duration_months
  end

  test "security events are purged exactly at 12 months" do
    deadline = @now - 12.months
    kept_event = SecurityEvent.create!(event_type: "platform_admin_manual_recovery", recorded_by: "system", occurred_at: deadline + 1.second)
    expired_event = SecurityEvent.create!(event_type: "platform_admin_manual_recovery", recorded_by: "system", occurred_at: deadline)

    RetentionPurgeJob.perform_now(at: @now)

    assert SecurityEvent.exists?(kept_event.id)
    assert_not SecurityEvent.exists?(expired_event.id)
  end

  test "closed product reports are purged after twelve months unless held" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    report, open_report = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pomme", published: true)
      [
        ProductReport.create!(product: product, reporter: seller, category: "third_party_rights", reason: "Litige", closed_at: @now - 12.months),
        ProductReport.create!(product: product, reporter: seller, category: "third_party_rights", reason: "En cours")
      ]
    end
    promote_admin(@admin)
    hold = ActsAsTenant.with_tenant(shop) { RetentionHold.place!(record: report, reason: "Litige", actor: @admin) }

    RetentionPurgeJob.perform_now(at: @now)
    ActsAsTenant.with_tenant(shop) do
      assert ProductReport.exists?(report.id)
      assert ProductReport.exists?(open_report.id)
      hold.release!(actor: @admin)
    end
    RetentionPurgeJob.perform_now(at: @now)
    ActsAsTenant.with_tenant(shop) do
      assert_not ProductReport.exists?(report.id)
      assert ProductReport.exists?(open_report.id)
    end
  end

  test "review evidence expires at twelve months while decisions are anonymized after three years" do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    closed_at = @now - 12.months + 1.second
    review, decision, event, blob = ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pomme", published: true)
      event = ProductModerationEvent.create!(product: product, actor: @admin, measure: "suspended",
        category: "third_party_rights", reason: "Données privées", corrections: "Corriger", closed_at: closed_at)
      review = ProductModerationReview.create!(product: product, seller: seller, product_moderation_event: event,
        reference: SecureRandom.uuid, status: "decided", statement: "Dossier privé", acknowledgement_due_on: closed_at.to_date,
        decision_due_on: closed_at.to_date, decided_at: closed_at, closed_at: closed_at)
      decision = ProductModerationResolution.create!(product: product, product_moderation_review: review,
        product_moderation_event: event, actor: @admin, category: event.category, outcome: "lift", reason: "Motif privé", decided_at: closed_at)
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("%PDF-1.4\nprivé"), filename: "preuve.pdf", content_type: "application/pdf", identify: false)
      ProductReviewAttachment.create!(product_moderation_review: review, blob: blob, scan_status: "clean")
      [ review, decision, event, blob ]
    end
    promote_admin(@admin)
    hold = ActsAsTenant.with_tenant(shop) { RetentionHold.place!(record: review, reason: "Contestation", actor: @admin) }
    RetentionPurgeJob.perform_now(at: @now + 1.second)
    ActsAsTenant.with_tenant(shop) do
      assert ProductModerationReview.exists?(review.id)
      assert blob.service.exist?(blob.key)
      hold.release!(actor: @admin)
    end
    RetentionPurgeJob.perform_now(at: @now + 1.second)
    ActsAsTenant.with_tenant(shop) do
      assert_not ProductModerationReview.exists?(review.id)
      assert ProductModerationResolution.exists?(decision.id)
      assert_nil decision.reload.product_moderation_review_id
      assert ProductModerationEvent.exists?(event.id)
    end
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)

    RetentionPurgeJob.perform_now(at: closed_at + 36.months - 1.second)
    assert_equal 0, AnonymizedModerationDecision.count
    RetentionPurgeJob.perform_now(at: closed_at + 36.months)
    ActsAsTenant.with_tenant(shop) do
      assert_not ProductModerationResolution.exists?(decision.id)
      assert_not ProductModerationEvent.exists?(event.id)
    end
    assert_equal %w[lift suspended], AnonymizedModerationDecision.order(:decision).pluck(:decision)
    assert_not_includes AnonymizedModerationDecision.column_names, "product_id"
    assert_not_includes AnonymizedModerationDecision.column_names, "reason"
    RetentionPurgeJob.perform_now(at: closed_at + 36.months)
    assert_equal 2, AnonymizedModerationDecision.count
  end

  test "assistance purge requires closure and respects a hold until it is released" do
    deadline = @now - 12.months
    open_request = AccountAssistanceRequest.create!(contact_email: "open@example.com", created_at: deadline - 1.year)
    held_request = AccountAssistanceRequest.create!(contact_email: "held@example.com", created_at: deadline - 1.year)
    due_request = AccountAssistanceRequest.create!(contact_email: "due@example.com", created_at: deadline - 1.year)
    recent_request = AccountAssistanceRequest.create!(contact_email: "recent@example.com", created_at: deadline - 1.year)
    promote_admin(@admin)
    held_request.close!(actor: @admin, at: deadline)
    due_request.close!(actor: @admin, at: deadline)
    recent_request.close!(actor: @admin, at: deadline + 1.second)
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "AccountAssistanceRequest", subject_id: held_request.id.to_s)
    hold = RetentionHold.place!(record: held_request, reason: "Litige en cours", actor: @admin)

    assert_equal [ 1, 1 ], RetentionPurge.new(@now).account_assistance_requests(deadline)
    assert AccountAssistanceRequest.exists?(open_request.id)
    assert AccountAssistanceRequest.exists?(held_request.id)
    assert AccountAssistanceRequest.exists?(recent_request.id)
    assert_not AccountAssistanceRequest.exists?(due_request.id)

    hold.release!(actor: @admin)
    assert_equal [ 1, 0 ], RetentionPurge.new(@now).account_assistance_requests(deadline)
    assert_not AccountAssistanceRequest.exists?(held_request.id)
    assert_equal [ 0, 0 ], RetentionPurge.new(@now).account_assistance_requests(deadline)
  end

  test "assistance closure requires verified administrator MFA" do
    request = AccountAssistanceRequest.create!(contact_email: "open@example.com")
    assert_raises(SecurityError) { request.close!(actor: users(:one)) }
    assert_equal "received", request.reload.status
    assert_nil request.closed_at
  end

  test "scheduled retention purges only closed assistance requests at the deadline" do
    deadline = @now - 12.months
    open_request = AccountAssistanceRequest.create!(contact_email: "open@example.com", created_at: deadline - 1.year)
    closed_request = AccountAssistanceRequest.create!(contact_email: "closed@example.com", created_at: deadline - 1.year)
    promote_admin(@admin)
    closed_request.close!(actor: @admin, at: deadline)

    RetentionPurgeJob.perform_now(at: @now)

    assert AccountAssistanceRequest.exists?(open_request.id)
    assert_not AccountAssistanceRequest.exists?(closed_request.id)
  end

  test "security and administrative logs with holds are preserved" do
    event = SecurityEvent.create!(event_type: "platform_admin_manual_recovery", recorded_by: "system", occurred_at: @now - 12.months)
    log = PlatformAdminAccessLog.create!(actor: @admin, subject_type: "User", subject_id: "1", reason: "support", created_at: @now - 36.months)
    promote_admin(@admin)
    RetentionHold.place!(record: event, reason: "Incident", actor: @admin)
    RetentionHold.place!(record: log, reason: "Procédure", actor: @admin)

    RetentionPurgeJob.perform_now(at: @now)

    assert SecurityEvent.exists?(event.id)
    assert PlatformAdminAccessLog.exists?(log.id)
  end

  test "admin access logs are kept 3 years" do
    old_log = PlatformAdminAccessLog.create!(actor: @admin, subject_type: "User", subject_id: "1", reason: "support", created_at: @now - 36.months)
    recent_log = PlatformAdminAccessLog.create!(actor: @admin, subject_type: "User", subject_id: "1", reason: "support", created_at: @now - 36.months + 1.second)

    RetentionPurgeJob.perform_now(at: @now)

    assert_not PlatformAdminAccessLog.exists?(old_log.id)
    assert PlatformAdminAccessLog.exists?(recent_log.id)
  end

  test "rejected applications are deleted with documents and files at 12 months after the decision" do
    application, document = rejected_application(users(:one), @now - 12.months + 1.second)
    blob = document.file.blob

    RetentionPurgeJob.perform_now(at: @now)
    assert SellerApplication.exists?(application.id)

    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: @now + 1.second) }
    assert_not SellerApplication.exists?(application.id)
    assert_not SellerApplicationDocument.exists?(document.id)
    assert_equal 0, SellerApplicationEvent.where(seller_application_id: application.id).count
    assert_equal 0, ActiveStorage::Attachment.where(record_type: "SellerApplicationDocument", record_id: document.id).count
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)
  end

  test "a resubmitted application is never purged as rejected" do
    application, = rejected_application(users(:one), @now - 13.months)
    application.update_columns(status: "under_review")

    RetentionPurgeJob.perform_now(at: @now)

    assert SellerApplication.exists?(application.id)
  end

  test "abandoned drafts are purged 12 months after the last activity and accepted ones are kept" do
    draft = SellerApplication.create!(user: users(:one), created_at: @now - 12.months, updated_at: @now - 12.months)
    accepted = SellerApplication.create!(user: users(:two), status: "accepted", created_at: @now - 40.months)
    active_draft = SellerApplication.create!(user: User.create!(email_address: "x@example.com", password: "password", password_confirmation: "password"), created_at: @now - 20.months, updated_at: @now - 20.months)
    active_draft.events.create!(event_type: "application_updated", occurred_at: @now - 12.months + 1.second)

    RetentionPurgeJob.perform_now(at: @now)

    assert_not SellerApplication.exists?(draft.id)
    assert SellerApplication.exists?(accepted.id)
    assert SellerApplication.exists?(active_draft.id)
  end

  test "accepted documents are purged five years after actual shop closure while the decision is retained" do
    user = users(:one)
    application = SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)
    version = application.versions.create!
    document = version.documents.create!(
      requirement_name: "Justificatif",
      file: { io: StringIO.new("%PDF-1.4\nevidence"), filename: "proof.pdf", content_type: "application/pdf" }
    )
    blob = document.file.blob
    decision = application.events.create!(event_type: "accepted", occurred_at: @now - 8.years, reason: "Dossier validé")
    shop = Shop.create!(user: user, seller_application: application, name: "Ferme")

    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: @now) }
    assert SellerApplicationDocument.exists?(document.id)
    assert blob.service.exist?(blob.key)

    shop.update!(closed_at: @now - 60.months + 1.second)
    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: @now) }
    assert SellerApplicationDocument.exists?(document.id)

    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: @now + 1.second) }
    assert_not SellerApplicationDocument.exists?(document.id)
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)
    assert SellerApplication.exists?(application.id)
    assert SellerApplicationEvent.exists?(decision.id)
    assert_equal @now - 8.years, decision.reload.occurred_at
    assert_equal "Dossier validé", decision.reason
    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: @now + 1.second) }
    assert_equal 0, RetentionPurgeLog.where(category: "seller_application_accepted").order(:id).last.purged_count
  end

  test "a hold preserves accepted documents after shop closure" do
    user = users(:one)
    application = SellerApplication.create!(user: user, status: "accepted")
    user.update!(seller: true)
    shop = Shop.create!(user: user, seller_application: application, name: "Ferme", closed_at: @now - 61.months)
    document = application.versions.create!.documents.create!(
      requirement_name: "Justificatif",
      file: { io: StringIO.new("%PDF-1.4\nevidence"), filename: "proof.pdf", content_type: "application/pdf" }
    )
    promote_admin(@admin)
    hold = RetentionHold.place!(record: application, reason: "Contestation", actor: @admin)

    RetentionPurgeJob.perform_now(at: @now)
    assert SellerApplicationDocument.exists?(document.id)
    assert_equal 1, RetentionPurgeLog.where(category: "seller_application_accepted").last.held_count
    hold.release!(actor: @admin)
    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: @now) }
    assert_not SellerApplicationDocument.exists?(document.id)
    assert Shop.exists?(shop.id)
  end

  test "a recent version modification prevents abandonment even without an event" do
    application = SellerApplication.create!(user: users(:one), created_at: @now - 20.months, updated_at: @now - 20.months)
    application.versions.create!(created_at: @now - 20.months, updated_at: @now - 12.months + 1.second)

    RetentionPurgeJob.perform_now(at: @now)

    assert SellerApplication.exists?(application.id)
  end

  test "a recent document modification prevents abandonment" do
    application = SellerApplication.create!(user: users(:one), created_at: @now - 20.months, updated_at: @now - 20.months)
    version = application.versions.create!(created_at: @now - 20.months, updated_at: @now - 20.months)
    version.documents.create!(
      requirement_name: "Justificatif",
      created_at: @now - 20.months,
      updated_at: @now - 12.months + 1.second,
      file: { io: StringIO.new("%PDF-1.4\ncontenu"), filename: "j.pdf", content_type: "application/pdf" }
    )

    RetentionPurgeJob.perform_now(at: @now)

    assert SellerApplication.exists?(application.id)
  end

  test "a contestation suspends an abandoned draft purge" do
    application = SellerApplication.create!(user: users(:one), created_at: @now - 13.months, updated_at: @now - 13.months)
    promote_admin(@admin)
    hold = RetentionHold.place!(record: application, reason: "Contestation", actor: @admin)

    RetentionPurgeJob.perform_now(at: @now)
    assert SellerApplication.exists?(application.id)
    hold.release!(actor: @admin)
    RetentionPurgeJob.perform_now(at: @now)
    assert_not SellerApplication.exists?(application.id)
  end

  test "a retention hold suspends purges until released" do
    application, = rejected_application(users(:one), @now - 13.months)
    promote_admin(@admin)
    hold = RetentionHold.place!(record: application, reason: "Contestation en cours", actor: @admin)

    RetentionPurgeJob.perform_now(at: @now)
    assert SellerApplication.exists?(application.id)
    assert_equal 1, RetentionPurgeLog.where(category: "seller_application_rejected").last.held_count

    hold.release!(actor: @admin)
    RetentionPurgeJob.perform_now(at: @now)
    assert_not SellerApplication.exists?(application.id)
  end

  test "holds require a verified platform administrator" do
    application = SellerApplication.create!(user: users(:one))

    assert_raises(SecurityError) { RetentionHold.place!(record: application, reason: "x", actor: users(:one)) }
  end

  test "scan rejected events are purged at 12 months unless the application is held" do
    application = SellerApplication.create!(user: users(:one), updated_at: @now)
    application.events.create!(event_type: "document_scan_rejected", occurred_at: @now - 12.months)
    kept = application.events.create!(event_type: "document_scan_rejected", occurred_at: @now - 12.months + 1.second)

    RetentionPurgeJob.perform_now(at: @now)

    assert_equal [ kept.id ], application.events.pluck(:id)
  end

  test "purge is idempotent and its log holds only counters" do
    SecurityEvent.create!(event_type: "platform_admin_manual_recovery", recorded_by: "system", occurred_at: @now - 13.months)

    RetentionPurgeJob.perform_now(at: @now)
    RetentionPurgeJob.perform_now(at: @now)

    logs = RetentionPurgeLog.where(category: "security_events").order(:id)
    assert_equal [ 1, 0 ], logs.map(&:purged_count)
    assert_equal %w[category created_at held_count id purged_count ran_at updated_at], RetentionPurgeLog.column_names.sort
    assert_equal RetentionPolicy.active.size * 2, RetentionPurgeLog.count
  end

  test "purge logs are removed after 12 months" do
    old_log = RetentionPurgeLog.create!(category: "security_events", ran_at: @now - 12.months)

    RetentionPurgeJob.perform_now(at: @now)

    assert_not RetentionPurgeLog.exists?(old_log.id)
  end

  test "collaborator invitations are deleted 30 days after expiry and leave only an expiry event" do
    shop = staff_shop
    expired, accepted, recent = ActsAsTenant.with_tenant(shop) do
      [
        staff_invitation(shop, "a@example.com", @now - 30.days),
        staff_invitation(shop, "b@example.com", @now - 30.days, accepted_at: @now - 36.days),
        staff_invitation(shop, "c@example.com", @now - 30.days + 1.second)
      ]
    end

    RetentionPurgeJob.perform_now(at: @now)
    RetentionPurgeJob.perform_now(at: @now)

    ActsAsTenant.with_tenant(shop) do
      assert_not ShopStaffInvitation.exists?(expired.id)
      assert_not ShopStaffInvitation.exists?(accepted.id)
      assert ShopStaffInvitation.exists?(recent.id)
      event = ShopStaffEvent.sole
      assert_equal [ "invitation_expired", nil, expired.invitation_reference ], [ event.action, event.actor_id, event.invitation_reference ]
      assert_equal expired.expires_at, event.occurred_at
    end
    assert_equal [ 2, 0 ], RetentionPurgeLog.where(category: "shop_staff_invitations").order(:id).pluck(:purged_count).first(2)
  end

  test "collaborator rights history is kept three years" do
    shop = staff_shop
    ActsAsTenant.with_tenant(shop) do
      [ @now - 36.months, @now - 36.months + 1.second ].each do |at|
        ShopStaffEvent.create!(actor: shop.user, action: "invited", occurred_at: at)
      end
    end

    RetentionPurgeJob.perform_now(at: @now)

    ActsAsTenant.with_tenant(shop) { assert_equal [ @now - 36.months + 1.second ], ShopStaffEvent.pluck(:occurred_at) }
    assert_equal "active", RetentionPolicy.for("collaborator_permission_history").status
    assert_equal 168, RetentionPolicy.for("shop_staff_invitations").duration_hours
  end

  test "deferred categories are not executed" do
    RetentionPurgeJob.perform_now(at: @now)

    assert_equal RetentionPolicy.active.map(&:category).sort, RetentionPurgeLog.pluck(:category).sort
  end

  private
    def staff_shop
      seller = users(:one)
      application = SellerApplication.create!(user: seller, status: "accepted")
      seller.update!(seller: true)
      Shop.create!(user: seller, seller_application: application, name: "Ferme")
    end

    def staff_invitation(shop, email, expires_at, accepted_at: nil)
      ShopStaffInvitation.create!(shop:, invited_by: shop.user, recipient_email: email, permissions: [],
        token_digest: SecureRandom.hex(32), invitation_reference: SecureRandom.uuid,
        created_at: expires_at - 7.days, expires_at:, accepted_at:)
    end

    def rejected_application(user, decided_at)
      application = SellerApplication.create!(user:, status: "rejected", created_at: decided_at - 1.month)
      version = application.versions.create!
      document = version.documents.create!(
        requirement_name: "Justificatif",
        file: { io: StringIO.new("%PDF-1.4\ncontenu"), filename: "j.pdf", content_type: "application/pdf" }
      )
      application.events.create!(seller_application_version: version, event_type: "rejected", reason: "Motif", occurred_at: decided_at)
      [ application, document ]
    end

    def promote_admin(user)
      user.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "public-key", name: "Clé de test")
      MfaRecoveryCode.generate_for!(user: user)
      PlatformAdminPromotion.call(user: user)
      Current.session = user.sessions.create!(mfa_verified_at: Time.current)
    end
end

require "test_helper"
require "timeout"
require_relative "../test_helpers/professional_scenario_helper"

class PlatformExportAuthorizationWorkflowTest < ActiveSupport::TestCase
  include ProfessionalScenarioHelper

  setup do
    build_professional_scenario
    @order = ActsAsTenant.with_tenant(@shop) { submit_professional_order }
    @admin = @buyer
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Test")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    Current.session = @admin_session
  end

  class PlatformExportAuthorizationConcurrencyTest < ActiveSupport::TestCase
    self.use_transactional_tests = false

    setup do
      suffix = SecureRandom.hex(8)
      @seller = User.create!(email_address: "seller-#{suffix}@example.test", password: "password", seller: true)
      @admin = User.create!(email_address: "admin-#{suffix}@example.test", password: "password", email_verified_at: Time.current)
      @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "test-key", name: "Test")
      MfaRecoveryCode.generate_for!(user: @admin)
      PlatformAdminPromotion.call(user: @admin)
      @session = @admin.sessions.create!(mfa_verified_at: Time.current)
      @application = SellerApplication.create!(user: @seller, status: "accepted")
      @shop = Shop.create!(user: @seller, seller_application: @application, name: "Synthetic")
      Current.session = @session
      ActsAsTenant.with_tenant(@shop) do
        @point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Synthetic")
        @slot = @point.fulfillment_slots.create!(
          shop: @shop, starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
          closes_at: 1.day.from_now, capacity: 1
        )
        @order = Order.create!(
          user: @seller, fulfillment_slot: @slot, submission_key: SecureRandom.uuid, summary_digest: SecureRandom.hex,
          summary: { "point" => { "mode" => "pickup" } }, subtotal_cents: 0, fee_cents: 0, total_cents: 0
        )
        @authorization = PlatformExportAuthorizationWorkflow.submit!(
          actor: @admin, sources: [ @order ], purpose: "Synthetic", recipient: "Synthetic", reason: "Synthetic"
        )
        PlatformExportAuthorizationWorkflow.decide!(
          actor: @admin, authorization_id: @authorization.id, decision: "approved",
          scope_digest: @authorization.scope_digest, reason: "Synthetic"
        )
      end
    end

    teardown do
      Current.reset
      ActsAsTenant.without_tenant do
        PlatformExportAuthorizationEvent.where(shop_id: @shop.id).delete_all
        PlatformExportAttempt.where(shop_id: @shop.id).delete_all
        PlatformExportAuthorizationItem.where(shop_id: @shop.id).delete_all
        PlatformExportAuthorization.where(shop_id: @shop.id).delete_all
        Order.where(id: @order.id).delete_all
        FulfillmentSlot.where(id: @slot.id).delete_all
        FulfillmentPoint.where(id: @point.id).delete_all
      end
      PlatformAdminAccessLog.where(actor_id: @admin.id).delete_all
      @shop.delete
      @application.delete
      @admin.sessions.delete_all
      @admin.webauthn_credentials.delete_all
      @admin.mfa_recovery_codes.delete_all
      @admin.delete
      @seller.delete
    end

    test "concurrent consumption reserves exactly one attempt" do
      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Current.session = Session.find(@session.id)
            ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
              ready << true
              start.pop
              PlatformExportAuthorizationWorkflow.consume!(
                actor: User.find(@admin.id), authorization_id: @authorization.id,
                scope_digest: @authorization.scope_digest, reason: "Synthetic"
              )
              :reserved
            end
          rescue PlatformExportAuthorizationWorkflow::InvalidTransition
            :rejected
          ensure
            Current.reset
          end
        end
      end
      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { start << true }
      assert_equal %i[rejected reserved], Timeout.timeout(15) { threads.map(&:value) }.sort
      ActsAsTenant.with_tenant(@shop) do
        assert_equal 1, @authorization.attempts.count
        assert_equal 1, @authorization.events.where(action: "reservation").count
        assert_equal "consumed", @authorization.reload.status
      end
    ensure
      2.times { start << true } if start
      threads&.each { |thread| thread.join(5) }
    end

    test "concurrent resolutions close the dossier only once" do
      ActsAsTenant.with_tenant(@shop) do
        PlatformExportAuthorizationWorkflow.consume!(actor: @admin, authorization_id: @authorization.id,
          scope_digest: @authorization.scope_digest, reason: "Synthetic")
        PlatformExportAuthorizationWorkflow.mark_uncertain!(actor: @admin, authorization_id: @authorization.id, reason: "Synthetic")
        PlatformExportAuthorizationWorkflow.review!(actor: @admin, authorization_id: @authorization.id, reason: "Synthetic")
      end
      results = race do |actor|
        PlatformExportAuthorizationWorkflow.resolve!(actor:, authorization_id: @authorization.id,
          outcome: "indeterminate", reason: "Synthetic")
      end
      assert_equal %i[rejected succeeded], results.sort
      ActsAsTenant.with_tenant(@shop) do
        assert_equal 1, @authorization.events.where(action: "resolution").count
        assert_equal 1, @authorization.events.where(action: "closure").count
        assert_equal "indeterminate", @authorization.attempts.sole.resolution_outcome
      end
    end

    test "expiry and consumption racing after the deadline never reserve an attempt" do
      ActsAsTenant.with_tenant(@shop) do
        now = Time.current
        PlatformExportAuthorization.where(id: @authorization.id).update_all(
          submitted_at: now - 2.days, pending_expires_at: now - 2.days + 168.hours,
          decided_at: now - 24.hours - 1.second, authorization_expires_at: now - 1.second
        )
      end
      results = race do |actor, index|
        if index.zero?
          PlatformExportAuthorizationWorkflow.expire!(actor:, authorization_id: @authorization.id, reason: "Synthetic")
        else
          PlatformExportAuthorizationWorkflow.consume!(actor:, authorization_id: @authorization.id,
            scope_digest: @authorization.scope_digest, reason: "Synthetic")
        end
      end
      assert_equal %i[rejected succeeded], results.sort
      ActsAsTenant.with_tenant(@shop) do
        assert_equal "expired", @authorization.reload.status
        assert_empty @authorization.attempts
      end
    end

    private
      def race
        ready = Queue.new
        start = Queue.new
        threads = 2.times.map do |index|
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              Current.session = Session.find(@session.id)
              ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
                ready << true
                start.pop
                yield User.find(@admin.id), index
                :succeeded
              end
            rescue PlatformExportAuthorizationWorkflow::InvalidTransition
              :rejected
            ensure
              Current.reset
            end
          end
        end
        Timeout.timeout(10) { 2.times { ready.pop } }
        2.times { start << true }
        Timeout.timeout(15) { threads.map(&:value) }
      ensure
        2.times { start << true } if start
        threads&.each { |thread| thread.join(5) }
      end
  end

  teardown { Current.reset }

  test "submission approval and one reservation are atomic and audited" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      assert_equal "pending", authorization.status
      assert_equal authorization.submitted_at + 168.hours, authorization.pending_expires_at
      assert_equal [ "submission" ], authorization.events.pluck(:action)
      assert_equal 1, PlatformAdminAccessLog.where(subject_type: "PlatformExportAuthorization", subject_id: authorization.id.to_s).count

      decide(authorization, "approved")
      assert_equal authorization.reload.decided_at + 24.hours, authorization.authorization_expires_at
      attempt = consume(authorization)
      assert_equal "reserved", attempt.status
      assert_equal "consumed", authorization.reload.status
      assert_nil authorization.closed_at
      assert_equal %w[submission decision reservation], authorization.events.order(:id).pluck(:action)
      assert_equal 3, PlatformAdminAccessLog.where(subject_type: "PlatformExportAuthorization", subject_id: authorization.id.to_s).count
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { consume(authorization) }
      assert_equal 1, authorization.attempts.count
      assert_raises(FiscalAccountingReport::Invalid) do
        FiscalAccountingReport.authorized_call(actor: @admin, records: [ @order ], reason: "Synthetic")
      end
    end
  end

  test "refusal and revocation close the dossier with the explicit reason" do
    ActsAsTenant.with_tenant(@shop) do
      refused = submit
      decide(refused, "refused")
      assert_equal "refused", refused.reload.status
      assert refused.closed_at
      assert_equal "Synthetic decision", refused.decision_reason
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { consume(refused) }

      revoked = submit
      decide(revoked, "approved")
      PlatformExportAuthorizationWorkflow.revoke!(actor: @admin, authorization_id: revoked.id, reason: "Synthetic revocation")
      assert_equal "revoked", revoked.reload.status
      assert_equal "Synthetic revocation", revoked.revocation_reason
      assert_equal "revocation", revoked.events.order(:id).last.action
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { consume(revoked) }
    end
  end

  test "expiration blocks decisions and use at the exact deadlines" do
    ActsAsTenant.with_tenant(@shop) do
      pending = submit
      travel_to(pending.pending_expires_at, with_usec: true) do
        refresh_session
        assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { decide(pending, "approved") }
        PlatformExportAuthorizationWorkflow.expire!(actor: @admin, authorization_id: pending.id, reason: "Expired pending request")
        assert_equal "expired", pending.reload.status
        assert pending.closed_at
      end
      refresh_session
      approved = submit
      decide(approved, "approved")
      travel_to(approved.reload.authorization_expires_at, with_usec: true) do
        refresh_session
        assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { consume(approved) }
        PlatformExportAuthorizationWorkflow.expire!(actor: @admin, authorization_id: approved.id, reason: "Expired approval")
        assert_equal "expired", approved.reload.status
      end
    end
  end

  test "an uncertain attempt requires a separate documented review before resolution and dossier closure" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      decide(authorization, "approved")
      attempt = consume(authorization)
      mark_uncertain(authorization)
      assert_equal "uncertain", attempt.reload.status
      assert_nil authorization.reload.closed_at
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { resolve(authorization) }
      assert_raises(PlatformExportAuthorizationWorkflow::Invalid) { resolve(authorization, outcome: "server_completed") }
      review(authorization)
      assert_nil attempt.reload.reviewed_at
      assert_nil authorization.reload.closed_at
      review_event = authorization.events.where(action: "review").sole
      assert_equal attempt.id, review_event.platform_export_attempt_id
      assert_equal attempt.attempt_key, review_event.evidence.fetch("attempt_key")
      resolve(authorization)
      assert_equal "resolved", attempt.reload.status
      assert_equal "indeterminate", attempt.resolution_outcome
      assert_equal review_event.occurred_at, attempt.reviewed_at
      assert_equal @admin.id, attempt.resolved_by_id
      assert_equal attempt.resolved_at, authorization.reload.closed_at
      assert_equal %w[result review resolution closure], authorization.events.order(:id).last(4).map(&:action)
      assert_equal "indeterminate", authorization.events.where(action: "closure").sole.evidence.fetch("outcome")
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { resolve(authorization) }
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { consume(authorization) }
      assert_raises(FiscalAccountingReport::Invalid) do
        FiscalAccountingReport.authorized_call(actor: @admin, records: [ @order ], reason: "Synthetic")
      end
    end
  end

  test "a documented review can explicitly conclude that no restitution occurred" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      decide(authorization, "approved")
      attempt = consume(authorization)
      mark_uncertain(authorization)
      review(authorization)
      assert_raises(PlatformExportAuthorizationWorkflow::Invalid) { resolve(authorization, outcome: "not_restituted") }
      resolve(authorization, outcome: "not_restituted", non_restitution_evidence: "Synthetic trace shows no transfer")
      assert_equal "not_restituted", attempt.reload.resolution_outcome
      assert_equal "Synthetic trace shows no transfer",
        authorization.events.where(action: "resolution").sole.evidence.fetch("non_restitution_evidence")
      assert authorization.reload.closed_at
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { consume(authorization) }
    end
  end

  test "expired listing is tenant scoped paginated audited and records late expiration without backdating" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      travel_to(authorization.pending_expires_at + 1.hour, with_usec: true) do
        refresh_session
        assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { decide(authorization, "approved") }
        page = PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 1, reason: "Synthetic review")
        entry = page.entries.sole
        assert_equal authorization.id, entry.id
        assert_equal "pending", entry.status
        assert_equal authorization.pending_expires_at, entry.deadline
        assert_equal 1, page.pagination.count
        assert PlatformAdminAccessLog.exists?(subject_type: "PlatformExportAuthorizationPage", actor_id: @admin.id)
        PlatformExportAuthorizationWorkflow.expire!(actor: @admin, authorization_id: authorization.id, reason: "Synthetic expiration")
        assert_equal Time.current, authorization.reload.closed_at
        assert_operator authorization.closed_at, :>, authorization.pending_expires_at
        assert_empty PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 1, reason: "Synthetic review").entries
        assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) do
          PlatformExportAuthorizationWorkflow.expire!(actor: @admin, authorization_id: authorization.id, reason: "Synthetic expiration")
        end
      end
    end
  end

  test "failed proof or access logging rolls back review and resolution" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      decide(authorization, "approved")
      attempt = consume(authorization)
      failure = -> { throw :abort }
      PlatformExportAuthorizationEvent.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { mark_uncertain(authorization) }
      ensure
        PlatformExportAuthorizationEvent.skip_callback(:create, :before, failure)
      end
      assert_equal "reserved", attempt.reload.status
      mark_uncertain(authorization)
      PlatformAdminAccessLog.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { review(authorization) }
      ensure
        PlatformAdminAccessLog.skip_callback(:create, :before, failure)
      end
      assert_empty authorization.events.where(action: "review")
      review(authorization)
      PlatformAdminAccessLog.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { resolve(authorization) }
      ensure
        PlatformAdminAccessLog.skip_callback(:create, :before, failure)
      end
      assert_equal "uncertain", attempt.reload.status
      assert_nil authorization.reload.closed_at
      assert_empty authorization.events.where(action: %w[resolution closure])
      %w[resolution closure].each do |action|
        failure_for_action = ->(event) { throw :abort if event.action == action }
        PlatformExportAuthorizationEvent.set_callback(:create, :before, failure_for_action)
        begin
          assert_raises(ActiveRecord::RecordNotSaved) { resolve(authorization) }
        ensure
          PlatformExportAuthorizationEvent.skip_callback(:create, :before, failure_for_action)
        end
        assert_equal "uncertain", attempt.reload.status
        assert_nil authorization.reload.closed_at
        assert_empty authorization.events.where(action: %w[resolution closure])
      end
    end
  end

  test "a review of another attempt cannot close this dossier" do
    ActsAsTenant.with_tenant(@shop) do
      first = submit
      second = submit
      [ first, second ].each do |authorization|
        decide(authorization, "approved")
        consume(authorization)
        mark_uncertain(authorization)
      end
      review(first)
      assert_raises(PlatformExportAuthorizationWorkflow::InvalidTransition) { resolve(second) }
      assert_nil second.reload.closed_at
      assert_equal "uncertain", second.attempts.sole.status
    end
  end

  test "unresolved dossier remains held until closure and the hold does not restart retention" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      decide(authorization, "approved")
      consume(authorization)
      mark_uncertain(authorization)
      review(authorization)
      assert_equal [ 0, 0 ], RetentionPurge.new(40.months.from_now).platform_export_authorizations(4.months.from_now)
      assert authorization.reload
      resolve(authorization)
      closed_at = authorization.reload.closed_at
      hold = RetentionHold.create!(record_type: "PlatformExportAuthorization", record_id: authorization.id,
        placed_by: @admin, placed_at: Time.current, reason: "Synthetic hold")
      travel_to(closed_at + 36.months, with_usec: true) do
        refresh_session
        assert_equal [ 0, 1 ], RetentionPurge.new(Time.current).platform_export_authorizations(Time.current - 36.months)
        hold.release!(actor: @admin)
        assert_equal [ 1, 0 ], RetentionPurge.new(Time.current).platform_export_authorizations(Time.current - 36.months)
        assert_not PlatformExportAuthorization.exists?(authorization.id)
      end
    end
  end

  test "review requires a recent MFA session and nonblank reason" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      decide(authorization, "approved")
      attempt = consume(authorization)
      mark_uncertain(authorization)
      assert_raises(PlatformExportAuthorizationWorkflow::Invalid) do
        PlatformExportAuthorizationWorkflow.review!(actor: @admin, authorization_id: authorization.id, reason: " ")
      end

      @admin_session.update!(mfa_verified_at: 31.minutes.ago)
      assert_raises(Pundit::NotAuthorizedError) { review(authorization) }
      assert_equal "uncertain", attempt.reload.status
      assert_empty authorization.events.where(action: "review")
    end
  end

  test "expired listing is bounded and fails closed when audit logging fails" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      20.times { authorization.dup.save! }
      travel_to(authorization.pending_expires_at, with_usec: true) do
        refresh_session
        first = PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 1, reason: "Synthetic review")
        second = PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 2, reason: "Synthetic review")
        assert_equal 21, first.pagination.count
        assert_equal 20, first.entries.size
        assert_equal 1, second.entries.size
        assert_empty first.entries.map(&:id) & second.entries.map(&:id)
        assert_raises(PlatformExportAuthorizationWorkflow::Invalid) do
          PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 0, reason: "Synthetic review")
        end
        failure = -> { throw :abort }
        PlatformAdminAccessLog.set_callback(:create, :before, failure)
        begin
          assert_raises(ActiveRecord::RecordNotSaved) do
            PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 1, reason: "Synthetic review")
          end
        ensure
          PlatformAdminAccessLog.skip_callback(:create, :before, failure)
        end
      end
    end
  end

  test "expired listing and review do not cross shop boundaries" do
    owner = User.create!(email_address: "other-review-seller@example.test", password: "password", seller: true)
    application = SellerApplication.create!(user: owner, status: "accepted")
    other_shop = Shop.create!(user: owner, seller_application: application, name: "Other")
    authorization = ActsAsTenant.with_tenant(@shop) { submit }
    travel_to(authorization.pending_expires_at, with_usec: true) do
      refresh_session
      ActsAsTenant.with_tenant(other_shop) do
        assert_empty PlatformExportAuthorizationWorkflow.expired_page!(actor: @admin, page: 1, reason: "Synthetic").entries
        assert_raises(ActiveRecord::RecordNotFound) do
          PlatformExportAuthorizationWorkflow.mark_uncertain!(actor: @admin, authorization_id: authorization.id, reason: "Synthetic")
        end
        assert_raises(ActiveRecord::RecordNotFound) do
          PlatformExportAuthorizationWorkflow.expire!(actor: @admin, authorization_id: authorization.id, reason: "Synthetic")
        end
      end
    end
  end

  test "missing stale or foreign MFA and missing reasons fail before mutation" do
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(PlatformExportAuthorizationWorkflow::Invalid) { submit(reason: " ") }
      @admin_session.update!(mfa_verified_at: 31.minutes.ago)
      assert_no_difference "PlatformExportAuthorization.count" do
        assert_raises(Pundit::NotAuthorizedError) { submit }
      end
      @admin_session.update!(mfa_verified_at: nil)
      assert_raises(Pundit::NotAuthorizedError) { submit }
      Current.session = @seller_session
      assert_raises(Pundit::NotAuthorizedError) { submit }
    end
  end

  test "the selected source and request scope cannot change before approval or consumption" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      assert_raises(PlatformExportAuthorizationWorkflow::ScopeChanged) do
        PlatformExportAuthorizationWorkflow.decide!(
          actor: @admin, authorization_id: authorization.id, decision: "approved",
          scope_digest: "0" * 64, reason: "Synthetic decision"
        )
      end
      PlatformExportAuthorization.where(id: authorization.id).update_all(recipient: "Altered recipient")
      assert_raises(PlatformExportAuthorizationWorkflow::ScopeChanged) { decide(authorization, "approved") }
      assert_equal "pending", authorization.reload.status

      authorization = submit
      decide(authorization, "approved")
      Order.where(id: @order.id).update_all(updated_at: 1.second.from_now)
      assert_raises(PlatformExportAuthorizationWorkflow::ScopeChanged) { consume(authorization) }
      assert_equal "approved", authorization.reload.status
      assert_empty authorization.attempts
    end
  end

  test "detached or cross tenant sources never authorize a selection" do
    other_owner = User.create!(email_address: "other-export-seller@example.test", password: "password", seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Other")
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      PlatformExportAuthorizationItem.detach_source!(
        source_type: "order", source_id: @order.id, shop_id: @shop.id,
        at: Time.current, reason: "Synthetic redaction"
      )
      assert_raises(PlatformExportAuthorizationWorkflow::ScopeChanged) { decide(authorization, "approved") }
    end
    ActsAsTenant.with_tenant(other_shop) do
      assert_raises(PlatformExportAuthorizationWorkflow::ScopeChanged) { submit }
    end
  end

  test "failure to write either evidence or audit log rolls back the entire transition" do
    ActsAsTenant.with_tenant(@shop) do
      authorization = submit
      failure = -> { throw :abort }
      PlatformExportAuthorizationEvent.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { decide(authorization, "approved") }
      ensure
        PlatformExportAuthorizationEvent.skip_callback(:create, :before, failure)
      end
      assert_equal "pending", authorization.reload.status
      assert_equal [ "submission" ], authorization.events.pluck(:action)

      PlatformAdminAccessLog.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { decide(authorization, "approved") }
      ensure
        PlatformAdminAccessLog.skip_callback(:create, :before, failure)
      end
      assert_equal "pending", authorization.reload.status
      assert_equal [ "submission" ], authorization.events.pluck(:action)
      assert_equal 1, PlatformAdminAccessLog.where(subject_type: "PlatformExportAuthorization", subject_id: authorization.id.to_s).count

      decide(authorization, "approved")
      PlatformAdminAccessLog.set_callback(:create, :before, failure)
      begin
        assert_raises(ActiveRecord::RecordNotSaved) { consume(authorization) }
      ensure
        PlatformAdminAccessLog.skip_callback(:create, :before, failure)
      end
      assert_equal "approved", authorization.reload.status
      assert_empty authorization.attempts
      assert_equal %w[submission decision], authorization.events.order(:id).pluck(:action)
    end
  end

  private
    def submit(reason: "Synthetic request")
      PlatformExportAuthorizationWorkflow.submit!(
        actor: @admin, sources: [ @order ], purpose: "Synthetic accounting purpose",
        recipient: "Synthetic recipient", reason:
      )
    end

    def decide(authorization, decision)
      PlatformExportAuthorizationWorkflow.decide!(
        actor: @admin, authorization_id: authorization.id, decision:, scope_digest: authorization.scope_digest,
        reason: "Synthetic decision"
      )
    end

    def consume(authorization)
      PlatformExportAuthorizationWorkflow.consume!(
        actor: @admin, authorization_id: authorization.id, scope_digest: authorization.scope_digest,
        reason: "Synthetic reservation"
      )
    end

    def mark_uncertain(authorization)
      PlatformExportAuthorizationWorkflow.mark_uncertain!(
        actor: @admin, authorization_id: authorization.id, reason: "Synthetic uncertain result"
      )
    end

    def review(authorization)
      PlatformExportAuthorizationWorkflow.review!(
        actor: @admin, authorization_id: authorization.id, reason: "Synthetic trace examination"
      )
    end

    def resolve(authorization, outcome: "indeterminate", non_restitution_evidence: nil)
      PlatformExportAuthorizationWorkflow.resolve!(
        actor: @admin, authorization_id: authorization.id, outcome:, non_restitution_evidence:,
        reason: "Synthetic review conclusion"
      )
    end

    def refresh_session
      @admin_session.update!(created_at: Time.current, last_activity_at: Time.current, mfa_verified_at: Time.current)
      Current.session = @admin_session
    end
end

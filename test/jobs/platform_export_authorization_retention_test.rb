require "test_helper"
require_relative "../test_helpers/professional_scenario_helper"

class PlatformExportAuthorizationRetentionTest < ActiveJob::TestCase
  include ProfessionalScenarioHelper

  setup do
    @now = Time.zone.local(2027, 6, 15, 4, 0, 0)
    build_professional_scenario
  end

  teardown { Current.reset }

  test "source deletion detaches its composite reference without deleting the scoped evidence" do
    note = ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      order.reload.delivery_note
    end
    item, source_reference = ActsAsTenant.with_tenant(@shop) do
      authorization = create_authorization
      item = authorization.items.create!(
        shop: @shop,
        source_type: "delivery_note",
        source_shop_id: @shop.id,
        delivery_note_id: note.id,
        source_reference: SecureRandom.uuid,
        snapshot_digest: "a" * 64
      )
      [ item, item.source_reference ]
    end

    ActsAsTenant.with_tenant(@shop) do
      DeliveryNote.where(id: note.id, shop_id: @shop.id).delete_all

      item.reload
      assert_nil item.delivery_note_id
      assert_nil item.source_shop_id
      assert_equal @shop.id, item.shop_id
      assert_equal source_reference, item.source_reference
      assert_equal "a" * 64, item.snapshot_digest
    end
  end

  test "source redaction records why the live reference was detached" do
    note = ActsAsTenant.with_tenant(@shop) do
      order = submit_professional_order
      deliver_professional_order(order)
      order.reload.delivery_note
    end
    item = ActsAsTenant.with_tenant(@shop) do
      authorization = create_authorization
      authorization.items.create!(
        shop: @shop,
        source_type: "delivery_note",
        source_shop_id: @shop.id,
        delivery_note_id: note.id,
        source_reference: SecureRandom.uuid,
        snapshot_digest: "a" * 64
      )
    end

    detached = ActsAsTenant.with_tenant(@shop) do
      PlatformExportAuthorizationItem.detach_source!(
        source_type: "delivery_note",
        source_id: note.id,
        shop_id: @shop.id,
        at: @now,
        reason: "Synthetic source redaction"
      )
    end

    assert_equal 1, detached
    ActsAsTenant.with_tenant(@shop) do
      item.reload
      assert_nil item.delivery_note_id
      assert_nil item.source_shop_id
      assert_equal @shop.id, item.shop_id
      assert_equal @now, item.source_unavailable_at
      assert_equal "Synthetic source redaction", item.source_unavailable_reason
    end
  end

  test "dossier and its proof are purged at 36 months after final closure unless held" do
    cutoff = @now - 36.months
    authorization, item, attempt, event = create_closed_dossier(closed_at: cutoff)
    newer_authorization, = create_closed_dossier(closed_at: cutoff + 1.second)
    held_authorization, = create_closed_dossier(closed_at: cutoff - 1.day)
    RetentionHold.create!(
      record_type: "PlatformExportAuthorization",
      record_id: held_authorization.id,
      placed_by: users(:two),
      placed_at: @now - 2.days,
      reason: "Synthetic conservation hold"
    )

    purged, held = RetentionPurge.new(@now).platform_export_authorizations(cutoff)

    assert_equal [ 1, 1 ], [ purged, held ]
    ActsAsTenant.with_tenant(@shop) do
      assert_not PlatformExportAuthorization.exists?(authorization.id)
      assert_not PlatformExportAuthorizationItem.exists?(item.id)
      assert_not PlatformExportAttempt.exists?(attempt.id)
      assert_not PlatformExportAuthorizationEvent.exists?(event.id)
      assert PlatformExportAuthorization.exists?(newer_authorization.id)
      assert PlatformExportAuthorization.exists?(held_authorization.id)
    end
  end

  test "uncertain open dossiers are not eligible for retention purge" do
    authorization = ActsAsTenant.with_tenant(@shop) { create_authorization(status: "consumed") }
    attempt = ActsAsTenant.with_tenant(@shop) do
      authorization.attempts.create!(
        shop: @shop,
        attempt_key: SecureRandom.uuid,
        status: "uncertain",
        reserved_at: @now - 40.months,
        finished_at: @now - 40.months,
        content_digest: "b" * 64
      )
    end

    purged, held = RetentionPurge.new(@now).platform_export_authorizations(@now)

    assert_equal [ 0, 0 ], [ purged, held ]
    ActsAsTenant.with_tenant(@shop) do
      assert PlatformExportAuthorization.exists?(authorization.id)
      assert PlatformExportAttempt.exists?(attempt.id)
    end
  end

  test "person deletion nullifies live actor references but retains the pseudonymous event proof" do
    actor = User.create!(
      email_address: "temporary-export-actor@example.test",
      password: "A-long-test-password-2026",
      password_confirmation: "A-long-test-password-2026"
    )
    authorization, event = ActsAsTenant.with_tenant(@shop) do
      authorization = create_authorization(requested_by: actor)
      event = authorization.events.create!(
        shop: @shop,
        actor:,
        actor_type: "user",
        actor_reference: PlatformExportAuthorizationEvent.actor_reference_for(
          actor:,
          authorization:
        ),
        actor_role: "platform_admin",
        action: "submission",
        occurred_at: @now,
        scope_digest: "c" * 64,
        evidence_version: 1,
        evidence: { "mfa_verified" => true }
      )
      [ authorization, event ]
    end
    actor_reference = event.actor_reference

    actor.delete

    ActsAsTenant.with_tenant(@shop) do
      assert_nil authorization.reload.requested_by_id
      assert_nil event.reload.actor_id
      assert_equal actor_reference, event.actor_reference
      assert_equal "platform_admin", event.actor_role
    end
  end

  test "retention policy assigns 36 months from dossier closure" do
    rule = RetentionPolicy.for("platform_export_authorizations")

    assert_equal 36, rule.duration_months
    assert_equal "active", rule.status
    assert_equal @now - 36.months, rule.cutoff(@now)
  end

  test "authorization expiry dates must match the approved seven-day and 24-hour windows" do
    submitted_at = @now
    ActsAsTenant.with_tenant(@shop) do
      pending = PlatformExportAuthorization.new(
        shop: @shop,
        purpose: "Synthetic date validation",
        recipient: "Synthetic accounting recipient",
        status: "pending",
        scope_version: 1,
        scope_digest: "d" * 64,
        submitted_at:,
        pending_expires_at: submitted_at + 6.days
      )
      approved = PlatformExportAuthorization.new(
        shop: @shop,
        purpose: "Synthetic date validation",
        recipient: "Synthetic accounting recipient",
        status: "approved",
        scope_version: 1,
        scope_digest: "d" * 64,
        submitted_at:,
        pending_expires_at: submitted_at + 168.hours,
        decided_at: submitted_at + 1.day,
        authorization_expires_at: submitted_at + 2.days + 1.second
      )

      assert_not pending.valid?
      assert_not approved.valid?
    end
  end

  private
    def create_authorization(status: "pending", requested_by: @buyer, closed_at: nil)
      submitted_at = @now - 40.months
      PlatformExportAuthorization.create!(
        shop: @shop,
        requested_by:,
        decided_by: status == "consumed" ? @buyer : nil,
        purpose: "Synthetic retention test",
        recipient: "Synthetic accounting recipient",
        status:,
        scope_version: 1,
        scope_digest: "d" * 64,
        submitted_at:,
        pending_expires_at: submitted_at + 168.hours,
        decided_at: status == "consumed" ? submitted_at + 168.hours : nil,
        authorization_expires_at: status == "consumed" ? submitted_at + 168.hours + 24.hours : nil,
        consumed_at: status == "consumed" ? (closed_at || @now) : nil,
        closed_at:
      )
    end

    def create_closed_dossier(closed_at:)
      ActsAsTenant.with_tenant(@shop) do
        authorization = create_authorization(status: "consumed", closed_at:)
        item = authorization.items.build(
          shop: @shop,
          source_type: "order",
          source_reference: SecureRandom.uuid,
          snapshot_digest: "e" * 64,
          source_unavailable_at: closed_at - 1.day,
          source_unavailable_reason: "Synthetic source expiry"
        )
        item.save!(validate: false)
        attempt = authorization.attempts.create!(
          shop: @shop,
          attempt_key: SecureRandom.uuid,
          status: "resolved",
          reserved_at: closed_at - 1.hour,
          finished_at: closed_at - 1.hour,
          reviewed_at: closed_at - 30.minutes,
          resolved_at: closed_at - 20.minutes,
          resolved_by: users(:two),
          resolution_outcome: "indeterminate",
          resolution_reason: "Synthetic indeterminate receipt",
          content_digest: "f" * 64
        )
        event = authorization.events.create!(
          shop: @shop,
          platform_export_attempt: attempt,
          attempt_authorization_id: authorization.id,
          attempt_shop_id: @shop.id,
          actor_type: "system",
          action: "closure",
          occurred_at: closed_at,
          scope_digest: "d" * 64,
          evidence_version: 1,
          evidence: { "result" => "indeterminate" }
        )
        [ authorization, item, attempt, event ]
      end
    end
end

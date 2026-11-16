require "test_helper"
require "timeout"

class OrderRetentionConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @seller = User.create!(email_address: "retention-race-seller@example.com", password: "password", seller: true)
    @buyer = User.create!(email_address: "retention-race-buyer@example.com", password: "password", email_verified_at: Time.current)
    @admin = User.create!(email_address: "retention-race-admin@example.com", password: "password", email_verified_at: Time.current)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: @application, name: "Retention race")
    ActsAsTenant.with_tenant(@shop) do
      point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Private")
      @slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
      @order = Order.create!(user: @buyer, fulfillment_slot: @slot, submission_key: SecureRandom.uuid,
        summary_digest: SecureRandom.hex, summary: { "point" => { "mode" => "pickup", "location" => "Private" } },
        status: "cancelled", subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      @order.order_events.create!(shop: @shop, actor: @seller, session_id: @seller_session.id,
        actor_role: "seller", action: "accept_cancellation", from_status: "submitted", to_status: "cancelled",
        operation: {}, created_at: 6.years.ago)
    end
  end

  teardown do
    Current.reset
    ActsAsTenant.without_tenant do
      RetentionHold.where(record_type: "Order", record_id: @order&.id).delete_all
      OrderPaymentRecord.where(shop_id: @shop&.id).delete_all
      OrderEvent.where(order_id: @order&.id).delete_all
      @order&.delete
      FulfillmentSlot.where(shop_id: @shop&.id).delete_all
      FulfillmentPoint.where(shop_id: @shop&.id).delete_all
      @shop&.delete
    end
    @application&.delete
    [ @admin, @seller, @buyer ].compact.each do |user|
      user.sessions.destroy_all
      user.webauthn_credentials.destroy_all
      user.mfa_recovery_codes.destroy_all
      user.delete
    end
  end

  test "a committed dispute wins against a purge waiting on the same order" do
    assert_equal "PostgreSQL", ActiveRecord::Base.connection.adapter_name
    locked = Queue.new
    release = Queue.new
    purge_pid = Queue.new
    hold_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Current.session = Session.find(@admin_session.id)
        ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
          Order.transaction do
            order = Order.lock.find(@order.id)
            RetentionHold.place!(record: order, reason: "Dispute", actor: User.find(@admin.id))
            locked << true
            release.pop
          end
        end
      ensure
        Current.reset
      end
    end
    Timeout.timeout(10) { locked.pop }
    purge_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        purge_pid << connection.select_value("SELECT pg_backend_pid()")
        RetentionPurge.new(Time.current).orders(nil)
      end
    end
    wait_until_blocked(purge_thread, Timeout.timeout(10) { purge_pid.pop })
    release << true
    hold_thread.value
    assert_equal [ 0, 1 ], purge_thread.value
    ActsAsTenant.with_tenant(@shop) do
      assert_equal @buyer.id, @order.reload.user_id
      assert_nil @order.anonymized_at
      assert RetentionHold.active.exists?(record_type: "Order", record_id: @order.id)
    end
  ensure
    release << true if release && hold_thread&.alive?
    hold_thread&.join(5)
    purge_thread&.join(5)
  end

  test "a payment operation waiting on anonymization cannot recreate personal history" do
    locked = Queue.new
    release = Queue.new
    workflow_pid = Queue.new
    purge_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActsAsTenant.without_tenant do
          Order.transaction do
            Order.lock.find(@order.id)
            result = RetentionPurge.new(Time.current).orders(nil)
            locked << result
            release.pop
          end
        end
      end
    end
    assert_equal [ 1, 0 ], Timeout.timeout(10) { locked.pop }
    workflow_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        Current.session = Session.find(@seller_session.id)
        ActsAsTenant.with_tenant(Shop.find(@shop.id)) do
          workflow_pid << connection.select_value("SELECT pg_backend_pid()")
          OrderWorkflow.call(order_id: @order.id, actor: User.find(@seller.id), action: "mark_paid", idempotency_key: "late")
        end
      rescue Pundit::NotAuthorizedError
        :not_authorized
      ensure
        Current.reset
      end
    end
    wait_until_blocked(workflow_thread, Timeout.timeout(10) { workflow_pid.pop })
    release << true
    purge_thread.value
    assert_equal :not_authorized, workflow_thread.value
    ActsAsTenant.with_tenant(@shop) do
      assert_nil @order.reload.user_id
      assert_equal "pending", @order.payment_status
      assert_empty @order.order_events.where(action: "mark_paid")
      assert_empty OrderPaymentRecord.where(order_id: @order.id)
    end
  ensure
    release << true if release && purge_thread&.alive?
    purge_thread&.join(5)
    workflow_thread&.join(5)
  end

  private
    def wait_until_blocked(thread, pid)
      Timeout.timeout(10) do
        loop do
          flunk "Operation completed before blocking: #{thread.value.inspect}" unless thread.alive?
          blocked = ActiveRecord::Base.uncached do
            ActiveRecord::Base.connection.select_value("SELECT cardinality(pg_blocking_pids(#{Integer(pid)}))")
          end
          break if blocked.positive?
          sleep 0.01
        end
      end
    end
end

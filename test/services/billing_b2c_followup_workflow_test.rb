unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_FOLLOWUP_TEST"] == "1"
  raise "B2C follow-up tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require_relative "../support/billing_issuer_assignment_stub"
require "timeout"

class BillingB2cFollowupWorkflowTest < ActiveSupport::TestCase
  include BillingIssuerAssignmentStub
  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  class AdminConnection < ActiveRecord::Base
    self.abstract_class = true
  end

  setup do
    @previous_billing = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    @seller = synthetic_user(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Synthetic follow-up shop")
    @seller_session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    shop_scope do
      Current.session = @seller_session
      @product = Product.create!(name: "Synthetic product", unit_code: "piece", minimum_quantity: 1,
        quantity_step: 1, published: true, tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.create!(shop: @shop, created_by: @seller, price_cents: 120,
        price_basis: "ttc", gross_unit_ht_cents: 100)
      ProductInventory.adjust!(product: @product, quantity: 100, movement_type: "receipt",
        reason: "Synthetic test stock", actor: @seller)
      @issuer = BillingIssuer.create!(shop: @shop, legal_reference: "SYNTHETIC-#{SecureRandom.uuid}",
        legal_identity: { "name" => "Synthetic issuer", "address" => "Synthetic address" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: @issuer)
    end
    AdminConnection.establish_connection(ENV.fetch("FOLLOWUP_ADMIN_URL"))
    Current.reset
  end

  teardown do
    AdminConnection.connection_pool.disconnect!
    Rails.configuration.x.billing_enabled = @previous_billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "creates a follow-up atomically and records a blocked assessment without an invoice or payment" do
    context = { "customer_kind" => "unknown", "sale_country" => "unknown",
      "invoice_request" => "requested", "delivery_destination" => "not_applicable" }
    order, handover = create_order!(context:)
    key = SecureRandom.uuid
    shop_scope do
      Current.set(session: @seller_session) do
        assert_equal handover.id, BillingB2cFollowup.find_by!(order_id: order.id).handover_event_id
        number = @issuer.reload.next_number
        documents = BillingDocument.count
        statements = []
        subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
        evaluation = nil
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          evaluation = assess(order, handover, key:)
        end
        assert_equal "blocked", evaluation.result
        assert_equal %w[customer_kind sale_country], evaluation.blocker_codes
        assert_equal @seller.id, evaluation.actor_id
        assert_equal number, @issuer.reload.next_number
        assert_equal documents, BillingDocument.count
        assert_empty statements.grep(/payment_status|order_payment_records/i)
      end
    end
  end

  test "blocks a cross shop issuer assignment without consuming a number" do
    order, handover = create_order!
    other_issuer = create_other_billing_issuer!
    before_number = shop_scope { @issuer.reload.next_number }
    other_number = ActsAsTenant.with_tenant(other_issuer.shop) { other_issuer.reload.next_number }
    shop_scope do
      Current.set(session: @seller_session) do
        evaluation = with_issuer_assignment(shop: @shop, issuer: other_issuer) { assess(order, handover) }
        assert_equal "blocked", evaluation.result
        assert_equal [ "issuer" ], evaluation.blocker_codes
        assert_equal before_number, @issuer.reload.next_number
        assert_empty BillingDocument.where(b2c_order_id: order.id)
      end
    end
    ActsAsTenant.with_tenant(other_issuer.shop) { assert_equal other_number, other_issuer.reload.next_number }
  end

  test "replays identical evaluations and refuses the same key with changed input" do
    order, handover = create_order!
    shop_scope do
      Current.set(session: @seller_session) do
        key = SecureRandom.uuid
        first = assess(order, handover, key:)
        assert_equal "eligible", first.result
        assert_equal first.id, assess(order, handover, key:).id
        assert_raises(BillingB2cFollowupWorkflow::Conflict) do
          assess(order, handover, key:, pickup: false)
        end
        assert_equal 1, BillingB2cFollowupEvaluation.where(order_id: order.id).count
        assert_empty BillingDocument.where(b2c_order_id: order.id)
      end
    end
  end

  test "does not replay an existing evaluation after session revocation" do
    order, handover = create_order!
    key = SecureRandom.uuid
    shop_scope do
      Current.set(session: @seller_session) do
        previous = assess(order, handover, key:)
        assert_equal "eligible", previous.result
        documents = BillingDocument.count
        number = @issuer.reload.next_number
        Session.find(@seller_session.id).destroy!

        assert_raises(Pundit::NotAuthorizedError) { assess(order, handover, key:) }
        assert_equal [ previous.id ], BillingB2cFollowupEvaluation.where(order_id: order.id).order(:id).pluck(:id)
        assert_equal documents, BillingDocument.count
        assert_equal number, @issuer.reload.next_number
      end
    end
  end

  test "does not replay an existing evaluation after changing shops" do
    order, handover = create_order!
    other_owner = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Other synthetic follow-up shop")
    ActsAsTenant.with_tenant(other_shop) do
      membership = ShopStaffMembership.create!(user: @seller, accepted_at: Time.current)
      membership.permissions.create!(shop: other_shop, permission: "deliveries", granted_by: other_owner, granted_at: Time.current)
    end
    key = SecureRandom.uuid
    shop_scope do
      Current.set(session: @seller_session) do
        previous = assess(order, handover, key:)
        previous_attributes = previous.attributes
        documents = ActsAsTenant.without_tenant { BillingDocument.count }
        number = @issuer.reload.next_number

        ShopSelection.select!(user: @seller, session: @seller_session, shop_id: other_shop.id,
          version: @seller_session.shop_context_version)
        assert_equal other_shop.id, Current.session.selected_shop_id
        assert_raises(Pundit::NotAuthorizedError) { assess(order, handover, key:) }
        ActsAsTenant.with_tenant(other_shop) do
          assert_raises(ActiveRecord::RecordNotFound) { assess(order, handover, key:) }
          assert_empty BillingB2cFollowupEvaluation.all
        end
        assert_equal [ previous_attributes ], BillingB2cFollowupEvaluation.order(:id).map(&:attributes)
        assert_equal documents, ActsAsTenant.without_tenant { BillingDocument.count }
        assert_equal number, @issuer.reload.next_number
      end
    end
  end

  test "concurrent identical assessments create only one evaluation" do
    order, handover = create_order!
    key = SecureRandom.uuid
    shop_scope do
      Current.set(session: @seller_session) do
        documents = BillingDocument.count
        number = @issuer.reload.next_number
        connection = ActiveRecord::Base.connection
        results = concurrently_assess(order, handover, key:, pickups: [ true, true ])
        results.each { |result| assert_kind_of BillingB2cFollowupEvaluation, result }
        assert_equal 1, results.map(&:id).uniq.size
        assert_equal [ "eligible" ], results.map(&:result).uniq
        connection.uncached do
          assert_equal [ results.first.id ], BillingB2cFollowupEvaluation.where(order_id: order.id).pluck(:id)
          assert_equal documents, BillingDocument.count
          assert_equal number, @issuer.reload.next_number
        end
      end
    end
  end

  test "concurrent assessments with the same key and different input conflict" do
    order, handover = create_order!
    key = SecureRandom.uuid
    shop_scope do
      Current.set(session: @seller_session) do
        documents = BillingDocument.count
        number = @issuer.reload.next_number
        connection = ActiveRecord::Base.connection
        results = concurrently_assess(order, handover, key:, pickups: [ true, false ])
        evaluations = results.grep(BillingB2cFollowupEvaluation)
        conflicts = results.grep(BillingB2cFollowupWorkflow::Conflict)
        assert_equal 1, evaluations.size
        assert_equal 1, conflicts.size
        connection.uncached do
          assert_equal [ evaluations.first.id ], BillingB2cFollowupEvaluation.where(order_id: order.id).pluck(:id)
          assert_equal documents, BillingDocument.count
          assert_equal number, @issuer.reload.next_number
        end
      end
    end
  end

  test "replay preserves the old result after correction while a new assessment uses the current event" do
    order, handover = create_order!
    shop_scope do
      Current.set(session: @seller_session) do
        key = SecureRandom.uuid
        first = assess(order, handover, key:)
        corrected = BillingB2cHandover.correct!(actor: @seller, order_id: order.id,
          request_key: SecureRandom.uuid, original_event_id: handover.id,
          items: order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity.to_s("F") } })
        assert_equal handover.id, BillingB2cFollowup.find_by!(order_id: order.id).handover_event_id
        assert_equal first.id, assess(order, handover, key:).id
        assert_raises(BillingB2cFollowupWorkflow::Conflict) { assess(order, handover) }
        second = assess(order, corrected)
        assert_equal corrected.id, second.handover_event_id
        assert_equal "eligible", second.result
        assert_empty BillingDocument.where(b2c_order_id: order.id)
      end
    end
  end

  test "a pickup without a request remains distinct from an unknown request" do
    context = { "customer_kind" => "consumer", "sale_country" => "france",
      "invoice_request" => "not_requested", "delivery_destination" => "not_applicable" }
    order, handover = create_order!(context:)
    shop_scope do
      Current.set(session: @seller_session) do
        assert_equal "not_requested", assess(order, handover, pickup: false).result
        assert_empty BillingDocument.where(b2c_order_id: order.id)
      end
    end
  end

  test "denies another shop and staff without invoice rights" do
    order, handover = create_order!
    staff = synthetic_user
    shop_scope do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(shop: @shop, permission: "deliveries", granted_by: @seller, granted_at: Time.current)
      session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
      Current.set(session:) do
        assert_raises(Pundit::NotAuthorizedError) { assess(order, handover, actor: staff) }
      end
    end
    other = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    other_shop = Shop.create!(user: other, seller_application: application, name: "Other synthetic shop")
    session = other.sessions.create!(selected_shop_id: other_shop.id, shop_context_version: 1)
    ActsAsTenant.with_tenant(other_shop) do
      Current.set(session:) do
        assert_raises(ActiveRecord::RecordNotFound) { assess(order, handover, actor: other) }
      end
    end
    shop_scope { assert_empty BillingB2cFollowupEvaluation.where(order_id: order.id) }
  end

  test "a waiting reassessment refuses a concurrently revoked session without writing" do
    assert_operator ActiveRecord::Base.connection_pool.size, :>=, 2
    order, handover = create_order!
    backend = Queue.new
    worker = nil
    shop_scope do
      Current.set(session: @seller_session) do
        previous = assess(order, handover)
        document_count = BillingDocument.count
        next_number = @issuer.reload.next_number
        connection = ActiveRecord::Base.connection
        blocking_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))

        User.transaction do
          User.lock("FOR NO KEY UPDATE").find(@seller.id)
          worker = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
              backend << worker_connection.select_value("SELECT pg_backend_pid()")
              ActsAsTenant.with_tenant(@shop) do
                Current.set(session: @seller_session, shop_access: nil, shop_context_snapshot: nil) do
                  assess(order, handover)
                end
              end
            rescue StandardError => error
              error
            ensure
              Current.reset
              ActsAsTenant.current_tenant = nil
            end
          end
          worker_pid = Integer(Timeout.timeout(10) { backend.pop })
          Timeout.timeout(10) do
            until connection.uncached {
              connection.select_value("SELECT #{blocking_pid} = ANY(pg_blocking_pids(#{worker_pid}))")
            }
              sleep 0.01
            end
          end
          Session.find(@seller_session.id).destroy!
        end

        assert_kind_of Pundit::NotAuthorizedError, Timeout.timeout(10) { worker.value }
        connection.uncached do
          assert_equal [ previous.id ], BillingB2cFollowupEvaluation.where(order_id: order.id).order(:id).pluck(:id)
          assert_equal document_count, BillingDocument.count
          assert_equal next_number, @issuer.reload.next_number
        end
      end
    end
  ensure
    worker.kill if worker&.alive?
    worker&.join
  end

  test "a waiting reassessment refuses a concurrent shop change without writing" do
    assert_operator ActiveRecord::Base.connection_pool.size, :>=, 2
    order, handover = create_order!
    other_owner = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Other synthetic follow-up shop")
    ActsAsTenant.with_tenant(other_shop) { ShopStaffMembership.create!(user: @seller, accepted_at: Time.current) }
    backend = Queue.new
    worker = nil
    shop_scope do
      Current.set(session: @seller_session) do
        previous = assess(order, handover)
        document_count = ActsAsTenant.without_tenant { BillingDocument.count }
        next_number = @issuer.reload.next_number
        connection = ActiveRecord::Base.connection
        blocking_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))

        User.transaction do
          User.lock("FOR NO KEY UPDATE").find(@seller.id)
          worker = Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
              backend << worker_connection.select_value("SELECT pg_backend_pid()")
              ActsAsTenant.with_tenant(@shop) do
                Current.set(session: @seller_session, shop_access: nil, shop_context_snapshot: nil) do
                  assess(order, handover)
                end
              end
            rescue StandardError => error
              error
            ensure
              Current.reset
              ActsAsTenant.current_tenant = nil
            end
          end
          worker_pid = Integer(Timeout.timeout(10) { backend.pop })
          Timeout.timeout(10) do
            until connection.uncached {
              connection.select_value("SELECT #{blocking_pid} = ANY(pg_blocking_pids(#{worker_pid}))")
            }
              sleep 0.01
            end
          end
          ShopSelection.select!(user: @seller, session: @seller_session, shop_id: other_shop.id,
            version: @seller_session.shop_context_version)
        end

        assert_kind_of Pundit::NotAuthorizedError, Timeout.timeout(10) { worker.value }
        connection.uncached do
          changed_session = Session.find(@seller_session.id)
          assert_equal other_shop.id, changed_session.selected_shop_id
          assert_equal 2, changed_session.shop_context_version
          assert_equal [ previous.id ], BillingB2cFollowupEvaluation.order(:id).pluck(:id)
          ActsAsTenant.with_tenant(other_shop) { assert_empty BillingB2cFollowupEvaluation.all }
          assert_equal document_count, ActsAsTenant.without_tenant { BillingDocument.count }
          assert_equal next_number, @issuer.reload.next_number
        end
      end
    end
  ensure
    worker.kill if worker&.alive?
    worker&.join
  end

  test "a direct model insertion cannot forge an evaluation" do
    order, handover = create_order!
    shop_scope do
      Current.set(session: @seller_session) do
        followup = BillingB2cFollowup.find_by!(order_id: order.id)
        digest = BillingB2cFollowupWorkflow.send(:request_digest, order:, followup:, user: @seller,
          handover_event_id: handover.id, pickup_invoice_requested: true)
        assert_raises(BillingB2cFollowupWorkflow::Invalid) do
          BillingB2cFollowupEvaluation.create!(shop_id: @shop.id, order_id: order.id, followup_id: followup.id,
            handover_event_id: handover.id, actor_id: @seller.id, request_key: SecureRandom.uuid,
            request_digest: digest, result: "blocked", blocker_codes: [ "technical" ])
        end
        assert_empty BillingB2cFollowupEvaluation.where(order_id: order.id)
        assert_empty BillingDocument.where(b2c_order_id: order.id)
      end
    end
  end

  test "a failed follow-up write rolls back the handover and cannot create an invoice" do
    order, = create_order!(handover: false)
    shop_scope do
      Current.set(session: @seller_session) do
        item = order.order_items.sole
        before = BillingDocument.count
        original = BillingB2cFollowup.method(:create!)
        begin
          BillingB2cFollowup.define_singleton_method(:create!) { |**| raise IOError, "Synthetic follow-up outage" }
          assert_raises(IOError) do
            BillingB2cHandover.record!(actor: @seller, order_id: order.id, request_key: SecureRandom.uuid,
              items: [ { order_item_id: item.id, quantity: item.quantity.to_s("F") } ])
          end
        ensure
          BillingB2cFollowup.define_singleton_method(:create!, original)
        end
        assert_empty BillingB2cHandoverEvent.where(order_id: order.id)
        assert_empty BillingB2cFollowup.where(order_id: order.id)
        assert_equal before, BillingDocument.count
      end
    end
  end

  test "a broken database guard blocks evaluation without issuing a document" do
    order, handover = create_order!
    admin = AdminConnection.connection
    admin.execute("ALTER TABLE public.billing_b2c_followups DISABLE TRIGGER billing_b2c_followups_immutable")
    shop_scope do
      Current.set(session: @seller_session) do
        documents = BillingDocument.count
        number = @issuer.reload.next_number
        assert_raises(BillingB2cFollowupGuard::Unavailable) { assess(order, handover) }
        assert_raises(BillingB2cFollowupGuard::Unavailable) do
          BillingB2cInvoiceWorkflow.issue!(actor: @seller, order_id: order.id, request_key: SecureRandom.uuid,
            pickup_invoice_requested: true)
        end
        assert_equal documents, BillingDocument.count
        assert_equal number, @issuer.reload.next_number
      end
    end
  ensure
    admin&.execute("ALTER TABLE public.billing_b2c_followups ENABLE ALWAYS TRIGGER billing_b2c_followups_immutable")
  end

  test "an archive integrity failure blocks assessment without creating a replacement" do
    order, handover = create_order!
    shop_scope do
      Current.set(session: @seller_session) do
        document = BillingB2cInvoiceWorkflow.issue!(actor: @seller, order_id: order.id,
          request_key: SecureRandom.uuid, pickup_invoice_requested: true)
        assert BillingDocumentFile.exists?(billing_document_id: document.id)
        original = BillingDocumentFile.instance_method(:verified_bytes!)
        begin
          BillingDocumentFile.define_method(:verified_bytes!) { raise BillingDocumentFileArchive::IntegrityError }
          number = @issuer.reload.next_number
          evaluation = assess(order, handover)
          assert_equal "blocked", evaluation.result
          assert_equal [ "technical" ], evaluation.blocker_codes
          assert_equal 1, BillingDocument.where(b2c_order_id: order.id, kind: "invoice").count
          assert_equal number, @issuer.reload.next_number
        ensure
          BillingDocumentFile.define_method(:verified_bytes!, original)
        end
      end
    end
  end

  private
    def concurrently_assess(order, handover, key:, pickups:)
      assert_operator ActiveRecord::Base.connection_pool.size, :>=, 3
      backend = Queue.new
      workers = []
      connection = ActiveRecord::Base.connection
      blocking_pid = Integer(connection.select_value("SELECT pg_backend_pid()"))

      User.transaction do
        User.lock("FOR NO KEY UPDATE").find(@seller.id)
        workers = pickups.map do |pickup|
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |worker_connection|
              backend << Integer(worker_connection.select_value("SELECT pg_backend_pid()"))
              ActsAsTenant.with_tenant(@shop) do
                Current.set(session: @seller_session, shop_access: nil, shop_context_snapshot: nil) do
                  assess(order, handover, key:, pickup:)
                end
              end
            rescue BillingB2cFollowupWorkflow::Conflict => error
              error
            ensure
              Current.reset
              ActsAsTenant.current_tenant = nil
            end
          end
        end
        pids = pickups.size.times.map { Timeout.timeout(10) { backend.pop } }
        blockers = ([ blocking_pid ] + pids).join(",")
        Timeout.timeout(10) do
          pids.each do |pid|
            until connection.uncached {
              connection.select_value(<<~SQL)
                SELECT wait_event_type = 'Lock' AND EXISTS (
                  SELECT 1 FROM unnest(pg_blocking_pids(#{pid})) AS blocker(pid)
                  WHERE blocker.pid IN (#{blockers})
                ) FROM pg_stat_activity WHERE pid = #{pid}
              SQL
            }
              sleep 0.01
            end
          end
        end
      end

      workers.map { |worker| Timeout.timeout(10) { worker.value } }
    ensure
      workers&.each { |worker| worker.kill if worker.alive? }
      workers&.each(&:join)
    end

    def synthetic_user(seller: false)
      User.create!(email_address: "followup-#{SecureRandom.uuid}@example.test",
        password: "synthetic-password", email_verified_at: Time.current, seller:)
    end

    def create_order!(context: nil, handover: true)
      context ||= { "customer_kind" => "consumer", "sale_country" => "france",
        "invoice_request" => "requested", "delivery_destination" => "not_applicable" }
      shop_scope do
        buyer = synthetic_user
        buyer_session = buyer.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
        point = FulfillmentPoint.create!(shop: @shop, name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
        slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
        cart = Cart.create!(user: buyer)
        cart.cart_items.create!(product: @product, quantity: 2)
        Current.session = buyer_session
        preview = OrderSubmission.prepare!(actor: buyer, cart_id: cart.id, slot_id: slot.id, b2c_context: context)
        order = OrderSubmission.call(actor: buyer, accepted_token: preview.fetch(:token))
        Current.session = @seller_session
        fulfillment = order.summary.slice("point", "slot_id", "slot")
        Order.where(id: order.id).update_all(status: "ready", confirmed_fulfillment: fulfillment,
          confirmed_fulfillment_at: Time.current)
        order.reload
        event = if handover
          BillingB2cHandover.record!(actor: @seller, order_id: order.id, request_key: SecureRandom.uuid,
            items: order.order_items.map { |item| { order_item_id: item.id, quantity: item.quantity.to_s("F") } })
        end
        [ order, event ]
      end
    end

    def assess(order, event, key: SecureRandom.uuid, pickup: true, actor: @seller)
      BillingB2cFollowupWorkflow.evaluate!(actor:, order_id: order.id, handover_event_id: event.id,
        request_key: key, pickup_invoice_requested: pickup)
    end

    def shop_scope(&block)
      ActsAsTenant.with_tenant(@shop, &block)
    end
end

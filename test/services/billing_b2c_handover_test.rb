# This file must fail before rails/test_help can load fixtures or maintain a schema.
unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_HANDOVER_TEST"] == "1"
  raise "B2C handover tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require "timeout"

class BillingB2cHandoverTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  setup do
    BillingB2cHandoverAccess.verify!
    Current.reset
    ActsAsTenant.current_tenant = nil
    @owner = synthetic_user(seller: true)
    @buyer = synthetic_user
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Synthetic handover farm")
    @session = @owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    ActsAsTenant.current_tenant = @shop
    Current.session = @session
    @point = FulfillmentPoint.create!(name: "Synthetic handover pickup", mode: "pickup", location: "Synthetic")
    @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
      ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
    @order = synthetic_order
    @items = [
      synthetic_item(@order, quantity: "2.125"),
      synthetic_item(@order, quantity: "1")
    ]
  end

  teardown do
    # Append-only evidence intentionally remains until the runner drops its database.
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "records a complete server-timestamped snapshot without changing the sale or invoking other workflows" do
    before_order = Order.where(id: @order.id).pick(:status, :updated_at, :fulfillment_revision)
    before_items = OrderItem.where(order_id: @order.id).order(:id).pluck(:id, :quantity, :updated_at)
    before_mail = ActionMailer::Base.deliveries.dup
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    from = database_time
    event = nil

    assert_no_enqueued_jobs do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { event = record }
    end
    assert_equal @shop.id, event.shop_id
    assert_equal @owner.id, event.actor_id
    assert_equal "record", event.action
    assert_nil event.original_event_id
    assert_equal snapshot, event.items
    assert_operator event.occurred_at, :>=, from
    assert_operator event.occurred_at, :<=, database_time
    assert_equal before_order, Order.where(id: @order.id).pick(:status, :updated_at, :fulfillment_revision)
    assert_equal before_items, OrderItem.where(order_id: @order.id).order(:id).pluck(:id, :quantity, :updated_at)
    assert_equal before_mail, ActionMailer::Base.deliveries
    writes = statements.grep(/\A\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b/i)
    assert_equal 1, writes.size
    assert_match(/\A\s*INSERT INTO "billing_b2c_handover_events"/, writes.sole)
    assert_empty statements.grep(/\b(?:payment\w*|\w*_cents)\b/i)
    assert_empty statements.grep(/SELECT\s+"orders"\.\*/i)
  end

  test "replays only identical normalized data without rewriting the timestamp" do
    key = SecureRandom.uuid
    first = record(key:)
    second = record(key:, items: input.reverse.map { |item| item.merge(quantity: BigDecimal(item[:quantity])) })
    assert_equal first.id, second.id
    assert_equal first.occurred_at, second.occurred_at
    assert_equal 1, events.count
    Order.where(id: @order.id).update_all(status: "delivered")
    assert_equal first.id, record(key:).id
    assert_raises(BillingB2cHandover::Conflict) do
      record(key:, items: input.map.with_index { |item, index| index.zero? ? item.merge(quantity: "1") : item })
    end
  end

  test "a key cannot be reused with another actor action predecessor or order" do
    key = SecureRandom.uuid
    first = record(key:)
    staff, session, = synthetic_staff("deliveries")
    in_context(staff, session) do
      assert_raises(BillingB2cHandover::Conflict) { record(key:, actor: staff) }
    end
    assert_raises(BillingB2cHandover::Conflict) { correct(first, key:) }
    second = correct(first)
    assert_raises(BillingB2cHandover::Conflict) { correct(second, key: second.request_key) }
    other = synthetic_order
    other_item = synthetic_item(other, quantity: "1")
    assert_raises(BillingB2cHandover::Conflict) do
      record(order: other, key:, items: [ { order_item_id: other_item.id, quantity: "1" } ])
    end
  end

  test "corrections form one immutable chain and exact replays survive supersession" do
    assert_nil BillingB2cHandover.active_for!(actor: @owner, order_id: @order.id)
    first = record
    assert first.active?
    original_attributes = first.attributes.deep_dup
    second = correct(first)
    assert_not first.active?
    assert second.active?
    assert_equal [ second.id ], events.active.pluck(:id)
    third = correct(second)
    assert_not second.active?
    assert third.active?
    assert_equal third.id, BillingB2cHandover.active_for!(actor: @owner, order_id: @order.id).id
    assert_equal first.id, second.original_event_id
    assert_equal second.id, third.original_event_id
    assert_equal original_attributes, first.reload.attributes
    assert_equal snapshot, third.items
    assert_equal second.id, correct(first, key: second.request_key).id
    assert_equal first.id, record(key: first.request_key).id
    assert_raises(BillingB2cHandover::Conflict) { correct(first) }
    assert_raises(BillingB2cHandover::Conflict) { record }
    assert_equal 3, events.count
  end

  test "withdrawal appends no handover and leaves the sale previous traces and documents untouched" do
    first = record
    current = correct(first)
    previous_traces = events.order(:id).map(&:attributes)
    Order.where(id: @order.id).update_all(status: "cancelled")
    before_order = Order.where(id: @order.id).pick(:status, :updated_at, :fulfillment_revision)
    before_items = OrderItem.where(order_id: @order.id).order(:id).pluck(:id, :quantity, :updated_at)
    before_mail = ActionMailer::Base.deliveries.dup
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    from = database_time
    withdrawal = nil

    assert_no_enqueued_jobs do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { withdrawal = invalidate(current) }
    end
    assert_equal "invalidate", withdrawal.action
    assert_equal current.id, withdrawal.original_event_id
    assert_equal @owner.id, withdrawal.actor_id
    assert_equal @shop.id, withdrawal.shop_id
    assert_equal @order.id, withdrawal.order_id
    assert_empty withdrawal.items
    assert_operator withdrawal.occurred_at, :>=, from
    assert_operator withdrawal.occurred_at, :<=, database_time
    assert_not first.active?
    assert_not current.active?
    assert_not withdrawal.active?
    assert_empty events.active
    assert_nil BillingB2cHandover.active_for!(actor: @owner, order_id: @order.id)
    assert_equal previous_traces, events.where.not(id: withdrawal.id).order(:id).map(&:attributes)
    assert_equal before_order, Order.where(id: @order.id).pick(:status, :updated_at, :fulfillment_revision)
    assert_equal before_items, OrderItem.where(order_id: @order.id).order(:id).pluck(:id, :quantity, :updated_at)
    assert_equal before_mail, ActionMailer::Base.deliveries
    writes = statements.grep(/\A\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b/i)
    assert_equal 1, writes.size
    assert_match(/\A\s*INSERT INTO "billing_b2c_handover_events"/, writes.sole)
    assert_empty statements.grep(/\b(?:payment\w*|\w*_cents|billing_documents|delivery_notes)\b/i)
  end

  test "withdrawal strictly replays and forbids any re-attestation without resurrecting old replays" do
    first = record
    current = correct(first)
    assert_raises(BillingB2cHandover::Conflict) { invalidate(first) }
    withdrawal = invalidate(current)
    assert_equal withdrawal.attributes, invalidate(current, key: withdrawal.request_key).attributes
    assert_equal first.id, record(key: first.request_key).id
    assert_equal current.id, correct(first, key: current.request_key).id
    assert_empty events.active

    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      [ first, current, withdrawal ].each do |predecessor|
        assert_raises(BillingB2cHandover::Conflict) { invalidate(predecessor) }
        assert_raises(BillingB2cHandover::Conflict) { correct(predecessor) }
      end
      error = assert_raises(BillingB2cHandover::Conflict) { record }
      assert_match(/Withdrawal is terminal/, error.message)
      assert_raises(BillingB2cHandover::Conflict) do
        BillingB2cHandoverEvent.new(event_attributes.merge(action: "correct",
          original_event_id: withdrawal.id)).save!(validate: false)
      end
    end
    assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b/i)
    assert_equal 3, events.count
    assert_empty events.active
  end

  test "withdrawal rejects request keys reused with another actor action predecessor or order" do
    first = record
    current = correct(first)
    assert_raises(BillingB2cHandover::Conflict) { invalidate(current, key: first.request_key) }
    withdrawal = invalidate(current)
    assert_raises(BillingB2cHandover::Conflict) { invalidate(first, key: withdrawal.request_key) }
    assert_raises(BillingB2cHandover::Conflict) { correct(current, key: withdrawal.request_key) }
    staff, session, = synthetic_staff("deliveries")
    in_context(staff, session) do
      assert_raises(BillingB2cHandover::Conflict) { invalidate(current, actor: staff, key: withdrawal.request_key) }
    end
    other_order = synthetic_order
    assert_raises(BillingB2cHandover::Conflict) do
      invalidate(current, order: other_order, key: withdrawal.request_key)
    end
    assert_equal 3, events.count
    assert_empty events.active
  end

  test "an unbilled withdrawal is corrected append only and can be withdrawn again" do
    first = record
    withdrawal = invalidate(first)
    original = events.order(:id).map(&:attributes)
    key = SecureRandom.uuid
    correction = amend(withdrawal, key:)
    assert_equal "attestation_error", correction.reason
    assert_equal withdrawal.id, correction.original_event_id
    assert_equal @owner.id, correction.actor_id
    assert_equal snapshot, correction.items
    assert_operator correction.occurred_at, :<=, database_time
    assert_equal original, events.where.not(id: correction.id).order(:id).map(&:attributes)
    assert_equal correction.id, amend(withdrawal, key:).id
    assert_raises(BillingB2cHandover::Conflict) { amend(withdrawal, key:, items: input.reverse.first(1)) }
    assert_raises(BillingB2cHandover::Conflict) { amend(withdrawal, key:, reason: "goods_returned") }
    assert correction.active?
    next_withdrawal = invalidate(correction)
    assert_empty events.active
    assert_equal next_withdrawal.id, amend(next_withdrawal).original_event_id
  end

  test "an unbilled correction may declare a subset but rejects foreign actors and excessive quantities" do
    withdrawal = invalidate(record)
    correction = amend(withdrawal, items: input.first(1))
    assert_equal snapshot.first(1), correction.items
    assert_equal withdrawal.id, correction.original_event_id
    assert_raises(BillingB2cHandover::Invalid) do
      amend(correction, items: [ input.first.merge(quantity: "999999999") ])
    end
    assert_raises(BillingB2cHandover::Conflict) { amend(withdrawal, reason: "goods_returned") }
    assert_raises(BillingB2cHandover::Invalid) { amend(withdrawal, reason: "free text") }
    staff, session, = synthetic_staff("orders")
    in_context(staff, session) do
      assert_raises(Pundit::NotAuthorizedError) { amend(withdrawal, actor: staff) }
    end
    assert_equal 3, events.count
  end

  test "SQL permits a partial unbilled correction only following the current withdrawal" do
    withdrawal = invalidate(record)
    attributes = event_attributes.merge(action: "amend", reason: "attestation_error",
      original_event_id: withdrawal.id)
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(attributes.merge(request_key: SecureRandom.uuid, reason: "goods_returned"))
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(attributes.merge(request_key: SecureRandom.uuid, reason: "free text"))
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(attributes.merge(request_key: SecureRandom.uuid, items: [ snapshot.first.merge("quantity" => "999999999") ]))
    end
    id = sql_insert(attributes.merge(items: snapshot.first(1), occurred_at: 10.years.ago))
    correction = events.find(id)
    assert_operator correction.occurred_at, :>, 1.minute.ago
    assert correction.active?
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(attributes.merge(request_key: SecureRandom.uuid, original_event_id: withdrawal.id))
    end
  end

  test "concurrent corrections cannot create two successors" do
    withdrawal = invalidate(record)
    results = concurrently { amend(withdrawal) }
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandoverEvent) }, results.inspect
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandover::Conflict) }, results.inspect
    connection.uncached { assert_equal 1, events.where(original_event_id: withdrawal.id).count }
  end

  test "rejects excessive empty duplicate foreign and malformed snapshots without evidence" do
    invalid = [
      nil, [], input + [ input.first ], [ input.first, input.first ],
      input.map { |item| item.merge(quantity: "0") },
      input.map { |item| item.merge(quantity: "999999999") },
      input.map { |item| item.merge(quantity: 1.0) },
      input.map { |item| item.merge(quantity: "1.0001") },
      input.map { |item| item.merge(quantity: "NaN") },
      input.map { |item| item.merge(quantity: "1e0") },
      input.map { |item| item.merge(quantity: "-1") },
      input.map { |item| item.merge(order_item_id: item[:order_item_id].to_s) },
      input.map { |item| item.merge(extra: true) },
      input.map { |item| item.transform_keys(&:to_s) }
    ]
    other = synthetic_order
    foreign = synthetic_item(other, quantity: "2.125")
    invalid << input.map.with_index { |item, index| index.zero? ? item.merge(order_item_id: foreign.id) : item }
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      invalid.each do |items|
        assert_raises(BillingB2cHandover::Invalid) { record(items:) }
        assert_equal 0, events.count
      end
    end
    assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b/i)
    first = record
    subset = input.first(1)
    corrected = correct(first, items: subset)
    assert_equal snapshot.first(1), corrected.items
    assert_equal 2, events.count
    [ nil, "", "not-a-uuid", "#{SecureRandom.uuid} ", "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF" ].each do |key|
      assert_raises(BillingB2cHandover::Invalid) { record(key:) }
    end
  end

  test "requires a selected seller owner or active staff with deliveries rather than orders" do
    staff, session, membership = synthetic_staff("orders")
    in_context(staff, session) do
      assert_raises(Pundit::NotAuthorizedError) { record(actor: staff) }
      membership.permissions.create!(shop: @shop, permission: "deliveries", granted_by: @owner, granted_at: Time.current)
      first = record(actor: staff)
      membership.permissions.find_by!(permission: "deliveries").destroy!
      assert_raises(Pundit::NotAuthorizedError) { record(actor: staff, key: first.request_key) }
      assert_raises(Pundit::NotAuthorizedError) { BillingB2cHandover.active_for!(actor: staff, order_id: @order.id) }
      assert_raises(Pundit::NotAuthorizedError) { invalidate(first, actor: staff) }
      membership.permissions.create!(shop: @shop, permission: "deliveries", granted_by: @owner, granted_at: Time.current)
      membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner)
      assert_raises(Pundit::NotAuthorizedError) { correct(first, actor: staff) }
      assert_raises(Pundit::NotAuthorizedError) { invalidate(first, actor: staff) }
    end
    @owner.update!(seller: false)
    assert_raises(Pundit::NotAuthorizedError) { record }
  end

  test "rejects closed shops inactive actors and restricted expired deleted or stale sessions" do
    @session.update!(restricted: true)
    assert_raises(Pundit::NotAuthorizedError) { record }
    @session.update!(restricted: false, created_at: 31.days.ago)
    assert_raises(Pundit::NotAuthorizedError) { record }
    @session.update!(created_at: Time.current)
    @owner.update_columns(moderation_suspended_at: Time.current)
    assert_raises(Pundit::NotAuthorizedError) { record }
    @owner.update_columns(moderation_suspended_at: nil)
    @shop.update_columns(closed_at: Time.current)
    assert_raises(Pundit::NotAuthorizedError) { record }
    @shop.update_columns(closed_at: nil)
    Session.where(id: @session.id).update_all(shop_context_version: 2)
    assert_raises(Pundit::NotAuthorizedError) { record }
    @session.reload
    Current.shop_context_snapshot = [ @session.id, @shop.id, 1 ]
    assert_raises(ShopSelection::StaleContext) { record }
    Current.shop_context_snapshot = nil
    Session.where(id: @session.id).delete_all
    assert_raises(Pundit::NotAuthorizedError) { record }
    assert_equal 0, events.count
  end

  test "requires tenant and selected shop and confines orders and predecessors to that shop" do
    first = record
    withdrawal = invalidate(first)
    other_owner = synthetic_user(seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Other synthetic farm")
    other_session = other_owner.sessions.create!(selected_shop_id: other_shop.id, shop_context_version: 1)
    other_order = nil
    other_items = nil
    ActsAsTenant.with_tenant(other_shop) do
      point = FulfillmentPoint.create!(name: "Other synthetic pickup", mode: "pickup", location: "Synthetic")
      slot = point.fulfillment_slots.create!(shop: other_shop, starts_at: 4.days.from_now,
        ends_at: 4.days.from_now + 1.hour, closes_at: 3.days.from_now, capacity: 10)
      other_order = synthetic_order(slot:)
      other_items = [ synthetic_item(other_order, quantity: "1") ]
    end
    foreign_event = BillingB2cHandoverEvent.new(event_attributes.merge(order_id: other_order.id))
    assert_not foreign_event.valid?
    assert_not_empty foreign_event.errors[:order]
    assert_raises(ActiveRecord::RecordNotFound) { record(order: other_order) }
    ActsAsTenant.with_tenant(nil) do
      assert_raises(Pundit::NotAuthorizedError) { record }
      assert_raises(ActsAsTenant::Errors::NoTenantSet) { BillingB2cHandoverEvent.count }
    end
    ActsAsTenant.with_tenant(other_shop) do
      assert_raises(Pundit::NotAuthorizedError) { record }
      Current.set(session: other_session) do
        assert_empty BillingB2cHandoverEvent.all
        assert_raises(BillingB2cHandover::Conflict) do
          BillingB2cHandover.amend!(actor: other_owner, order_id: other_order.id, request_key: SecureRandom.uuid,
            original_event_id: withdrawal.id, reason: "attestation_error",
            items: other_items.map { |item| { order_item_id: item.id, quantity: item.quantity } })
        end
        statements = []
        subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
        messages = []
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          [ first.id, BillingB2cHandover::MAX_ID ].each do |original_event_id|
            error = assert_raises(BillingB2cHandover::Conflict) do
              BillingB2cHandover.correct!(actor: other_owner, order_id: other_order.id, request_key: SecureRandom.uuid,
                original_event_id:,
                items: other_items.map { |item| { order_item_id: item.id, quantity: item.quantity } })
            end
            messages << error.message
            error = assert_raises(BillingB2cHandover::Conflict) do
              BillingB2cHandover.invalidate!(actor: other_owner, order_id: other_order.id,
                request_key: SecureRandom.uuid, original_event_id:)
            end
            messages << error.message
          end
        end
        assert_equal [ "Operation must reference the active attestation of this order" ], messages.uniq
        assert_empty statements.grep(/\A\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b/i)
        assert_empty BillingB2cHandoverEvent.all
      end
    end
  end

  test "does not fabricate historical handovers or accept professional anonymized or empty sales" do
    %w[submitted accepted preparing delivered cancelled refused].each do |status|
      # Synthetic setup only; the handover API never changes an order's status.
      Order.where(id: @order.id).update_all(status:, fulfillment_confirmation_required: false,
        confirmed_fulfillment: nil, confirmed_fulfillment_at: nil)
      assert_raises(BillingB2cHandover::Conflict) { record }
    end
    Order.where(id: @order.id).update_all(status: "ready")
    customer = ProfessionalCustomer.create!(name: "Synthetic professional", payment_terms: "Synthetic")
    Order.where(id: @order.id).update_all(professional_customer_id: customer.id)
    assert_raises(BillingB2cHandover::Invalid) { record }
    Order.where(id: @order.id).update_all(professional_customer_id: nil, anonymized_at: Time.current,
      user_id: nil, fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil)
    assert_raises(BillingB2cHandover::Invalid) { record }
    empty = synthetic_order
    assert_raises(BillingB2cHandover::Invalid) { record(order: empty, items: input) }
    assert_equal 0, events.count
  end

  test "model creation revalidates actor tenant snapshot and timestamp even without validations" do
    attributes = event_attributes
    assert_raises(Pundit::NotAuthorizedError) do
      BillingB2cHandoverEvent.new(attributes.merge(actor_id: @buyer.id)).save!(validate: false)
    end
    assert_raises(BillingB2cHandover::Invalid) do
      BillingB2cHandoverEvent.new(attributes.merge(items: [
        snapshot.first.merge("quantity" => "999999999")
      ])).save!(validate: false)
    end
    assert_raises(BillingB2cHandover::Invalid) do
      BillingB2cHandoverEvent.new(attributes.merge(occurred_at: 1.day.ago)).save!(validate: false)
    end
    assert_equal 0, events.count
    first = record
    assert_raises(BillingB2cHandover::Invalid) do
      BillingB2cHandoverEvent.new(event_attributes.merge(action: "invalidate",
        original_event_id: first.id)).save!(validate: false)
    end
    assert_raises(Pundit::NotAuthorizedError) do
      BillingB2cHandoverEvent.new(event_attributes.merge(action: "invalidate", items: [],
        original_event_id: first.id, actor_id: @buyer.id)).save!(validate: false)
    end
    assert_equal 1, events.count
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.update!(action: "correct") }
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.update_columns(actor_id: @buyer.id) }
    assert_raises(ActiveRecord::ReadOnlyRecord) { first.destroy! }
    assert_database_append_only { first.delete }
    assert_equal "record", first.reload.action
  end

  test "guards API model reads writes and migration before business access without opt in" do
    flags = ENV.to_h.slice("BILLING_ISOLATED_TEST", "BILLING_B2C_HANDOVER_TEST")
    BillingB2cHandoverEvent.columns
    BillingB2cHandoverEvent.primary_key
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    require Rails.root.join("db/migrate/20261217110000_create_billing_b2c_handover_events")
    require Rails.root.join("db/migrate/20261217150000_enable_b2c_partial_handovers")
    flags.each_key do |flag|
      ENV[flag] = "0"
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        assert_raises(BillingIsolatedSchemaGuard::Unavailable) { record }
        assert_raises(BillingIsolatedSchemaGuard::Unavailable) do
          BillingB2cHandover.invalidate!(actor: @owner, order_id: @order.id,
            request_key: SecureRandom.uuid, original_event_id: 1)
        end
        assert_raises(BillingIsolatedSchemaGuard::Unavailable) do
          BillingB2cHandover.amend!(actor: @owner, order_id: @order.id, request_key: SecureRandom.uuid,
            original_event_id: 1, reason: "attestation_error", items: input)
        end
        assert_raises(BillingIsolatedSchemaGuard::Unavailable) do
          BillingB2cHandover.active_for!(actor: @owner, order_id: @order.id)
        end
        assert_raises(BillingIsolatedSchemaGuard::Unavailable) { BillingB2cHandoverEvent.count }
        assert_raises(BillingIsolatedSchemaGuard::Unavailable) { BillingB2cHandoverEvent.create!(event_attributes) }
        if flag == "BILLING_ISOLATED_TEST"
          assert_raises(BillingIsolatedSchemaGuard::Unavailable) { CreateBillingB2cHandoverEvents.new.up }
          assert_raises(BillingIsolatedSchemaGuard::Unavailable) { EnableB2cPartialHandovers.new.up }
        end
      end
      ENV[flag] = flags.fetch(flag)
    end
    assert_empty statements
  ensure
    flags&.each { |key, value| ENV[key] = value }
  end

  test "SQL enforces nonempty subsets, quantities, identity, predecessor chain and server time" do
    foreign_order = synthetic_order
    foreign_item = synthetic_item(foreign_order, quantity: @items.first.quantity)
    [ [], [ snapshot.first, snapshot.first ],
      [ snapshot.first.merge("quantity" => "999999999") ],
      [ snapshot.first.merge("order_item_id" => foreign_item.id) ],
      snapshot.map { |item| item.merge("quantity" => "0") },
      snapshot.map { |item| item.merge("quantity" => "1.0001") },
      snapshot.map { |item| item.merge("quantity" => 1) },
      snapshot.map { |item| item.merge("extra" => "forbidden") },
      { "malformed" => true }
    ].each do |items|
      assert_raises(ActiveRecord::StatementInvalid) { sql_insert(event_attributes.merge(items:)) }
    end
    assert_equal 0, events.count
    first_id = sql_insert(event_attributes.merge(occurred_at: 10.years.ago))
    first = events.find(first_id)
    assert_operator first.occurred_at, :>, 1.minute.ago
    assert_raises(ActiveRecord::StatementInvalid) { sql_insert(event_attributes) }
    second_id = sql_insert(event_attributes.merge(action: "correct", original_event_id: first.id))
    assert_equal first.id, events.find(second_id).original_event_id
    third_id = sql_insert(event_attributes.merge(action: "correct", original_event_id: second_id,
      items: snapshot.first(1)))
    assert_equal snapshot.first(1), events.find(third_id).items
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(event_attributes.merge(action: "correct", original_event_id: first.id))
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(event_attributes.merge(action: "correct", original_event_id: second_id, request_key: first.request_key))
    end
    other = synthetic_order
    synthetic_item(other, quantity: "1")
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(event_attributes.merge(order_id: other.id, action: "correct", original_event_id: first.id))
    end
    assert_equal 3, events.count
  end

  test "SQL mutations are append-only and truncate lacks privileges with always enabled triggers" do
    first = record
    assert_database_append_only { events.update_all(actor_id: @buyer.id) }
    assert_database_append_only { events.delete_all }
    assert_equal false, connection.select_value(<<~SQL)
      SELECT has_table_privilege(current_user, 'public.billing_b2c_handover_events', 'TRUNCATE')
    SQL
    error = assert_raises(ActiveRecord::StatementInvalid) do
      connection.execute("TRUNCATE public.billing_b2c_handover_events")
    end
    assert_equal "42501", error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
    assert_equal @owner.id, first.reload.actor_id
    assert_equal 1, events.count
    assert_equal [ [ "b2c_handover_append", "A" ], [ "b2c_handover_no_truncate", "A" ] ],
      connection.select_rows(<<~SQL)
        SELECT tgname, tgenabled FROM pg_trigger
        WHERE tgrelid = 'public.billing_b2c_handover_events'::regclass AND NOT tgisinternal
        ORDER BY tgname
      SQL
  end

  test "SQL withdrawal requires an empty payload and the current same-order predecessor and is terminal" do
    attributes = event_attributes.merge(action: "invalidate", items: [])
    assert_raises(ActiveRecord::StatementInvalid) { sql_insert(attributes) }
    first = record
    current = correct(first)
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(attributes.merge(original_event_id: first.id))
    end
    other_order = synthetic_order
    assert_raises(ActiveRecord::StatementInvalid) do
      sql_insert(attributes.merge(order_id: other_order.id, original_event_id: current.id))
    end
    [ nil, {}, snapshot, snapshot.first(1) ].each do |items|
      assert_raises(ActiveRecord::StatementInvalid) do
        sql_insert(attributes.merge(original_event_id: current.id, items:))
      end
    end
    withdrawal_id = sql_insert(attributes.merge(original_event_id: current.id, occurred_at: 10.years.ago))
    withdrawal = events.find(withdrawal_id)
    assert_operator withdrawal.occurred_at, :>, 1.minute.ago
    assert_empty withdrawal.items
    assert_empty events.active
    [ first, current, withdrawal ].each do |predecessor|
      assert_raises(ActiveRecord::StatementInvalid) do
        sql_insert(event_attributes.merge(action: "correct", original_event_id: predecessor.id))
      end
      assert_raises(ActiveRecord::StatementInvalid) do
        sql_insert(event_attributes.merge(action: "invalidate", items: [], original_event_id: predecessor.id))
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) { sql_insert(event_attributes) }
    assert_database_append_only { events.where(id: withdrawal.id).delete_all }
    assert_database_append_only { events.where(id: first.id).update_all(actor_id: @buyer.id) }
    assert_equal 3, events.count
    assert_empty events.active
  end

  test "schema has composite foreign keys checks and uniqueness independent of Ruby" do
    foreign_keys = connection.foreign_keys(:billing_b2c_handover_events)
    order_fk = foreign_keys.find { |fk| fk.name == "b2c_handover_order_fk" }
    assert_equal %w[order_id shop_id], order_fk.column
    assert_equal %w[id shop_id], order_fk.primary_key
    predecessor_fk = foreign_keys.find { |fk| fk.name == "b2c_handover_predecessor_fk" }
    assert_equal %w[original_event_id shop_id order_id], predecessor_fk.column
    assert_equal %w[id shop_id order_id], predecessor_fk.primary_key
    assert foreign_keys.any? { |fk| fk.to_table == "shops" && fk.column == "shop_id" }
    assert foreign_keys.any? { |fk| fk.to_table == "users" && fk.column == "actor_id" }
    indexes = connection.indexes(:billing_b2c_handover_events)
    %w[b2c_handover_request b2c_handover_one_successor b2c_handover_one_root b2c_handover_identity].each do |name|
      assert indexes.find { |index| index.name == name }&.unique
    end
    assert_equal %w[b2c_handover_action b2c_handover_items b2c_handover_not_self b2c_handover_reason b2c_handover_time],
      connection.check_constraints(:billing_b2c_handover_events).map(&:name).sort
  end

  test "concurrent identical records converge and competing corrections cannot branch" do
    skip "Requires a pool with at least three connections" if ActiveRecord::Base.connection_pool.size < 3

    key = SecureRandom.uuid
    results = concurrently { record(key:) }
    assert results.all? { |result| result.is_a?(BillingB2cHandoverEvent) }, results.inspect
    assert_equal 1, results.map(&:id).uniq.size
    connection.uncached { assert_equal 1, events.count }
    first = results.first
    results = concurrently { correct(first) }
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandoverEvent) }
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandover::Conflict) }
    correction = results.grep(BillingB2cHandoverEvent).sole
    assert_equal "correct", correction.action
    assert_equal first.id, correction.original_event_id
    # Worker writes cannot invalidate the observing connection's query cache.
    connection.uncached do
      assert_equal [ first.id, correction.id ].sort, events.order(:id).pluck(:id)
      assert_equal 2, events.count
      assert_equal [ correction.id ], events.active.pluck(:id)
    end
  end

  test "concurrent identical withdrawals converge on one inactive event" do
    skip "Requires a pool with at least three connections" if ActiveRecord::Base.connection_pool.size < 3

    first = record
    key = SecureRandom.uuid
    results = concurrently { invalidate(first, key:) }
    assert results.all? { |result| result.is_a?(BillingB2cHandoverEvent) }, results.inspect
    assert_equal 1, results.map(&:id).uniq.size
    assert_equal "invalidate", results.first.action
    connection.uncached do
      assert_equal 2, events.count
      assert_empty events.active
    end
  end

  test "concurrent withdrawals with different keys have a single winner" do
    skip "Requires a pool with at least three connections" if ActiveRecord::Base.connection_pool.size < 3

    first = record
    results = concurrently { invalidate(first) }
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandoverEvent) }, results.inspect
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandover::Conflict) }, results.inspect
    connection.uncached do
      assert_equal 2, events.count
      assert_empty events.active
    end
  end

  test "a concurrent correction and withdrawal cannot both consume the same predecessor" do
    skip "Requires a pool with at least three connections" if ActiveRecord::Base.connection_pool.size < 3

    first = record
    results = concurrently { |index| index.zero? ? correct(first) : invalidate(first) }
    successors = results.grep(BillingB2cHandoverEvent)
    assert_equal 1, successors.size, results.inspect
    assert_equal 1, results.count { |result| result.is_a?(BillingB2cHandover::Conflict) }, results.inspect
    connection.uncached do
      assert_equal 1, events.where(original_event_id: first.id).count
      assert_not first.active?
      winner = successors.sole
      if winner.action == "correct"
        assert_equal [ winner.id ], events.active.pluck(:id)
        invalidate(winner)
      end
      assert_empty events.active
      assert_raises(BillingB2cHandover::Conflict) { correct(winner) }
    end
  end

  test "a waiting handover rechecks a concurrently revoked delivery permission before writing" do
    skip "Requires a pool with at least two connections" if ActiveRecord::Base.connection_pool.size < 2

    staff, session, membership = synthetic_staff("deliveries")
    backend = Queue.new
    worker = nil
    Shop.transaction do
      Shop.lock.find(@shop.id)
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |conn|
          backend << conn.select_value("SELECT pg_backend_pid()")
          ActsAsTenant.with_tenant(@shop) do
            Current.set(session:, shop_access: nil, shop_context_snapshot: nil) { record(actor: staff) }
          end
        rescue StandardError => error
          error
        ensure
          Current.reset
          ActsAsTenant.current_tenant = nil
        end
      end
      pid = Integer(Timeout.timeout(10) { backend.pop })
      Timeout.timeout(10) do
        until connection.uncached {
          connection.select_value("SELECT wait_event_type = 'Lock' FROM pg_stat_activity WHERE pid = #{pid}")
        }
          sleep 0.01
        end
      end
      membership.permissions.where(permission: "deliveries").delete_all
    end
    result = Timeout.timeout(10) { worker.value }
    assert_kind_of Pundit::NotAuthorizedError, result
    assert_equal 0, events.count
  ensure
    worker.kill if worker&.alive?
    worker&.join
  end

  private
    def synthetic_user(seller: false)
      User.create!(email_address: "handover-#{SecureRandom.uuid}@example.com", password: "synthetic-password",
        email_verified_at: Time.current, seller:)
    end

    def synthetic_order(slot: @slot)
      Order.create!(user: @buyer, fulfillment_slot: slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "point" => { "mode" => "pickup" } },
        status: "ready", fulfillment_confirmation_required: false, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
    end

    def synthetic_item(order, quantity:)
      product = Product.create!(name: "Synthetic handover item", unit_code: "kg", minimum_quantity: "0.001",
        quantity_step: "0.001", published: true)
      order.order_items.create!(product:, product_name: product.name, unit_code: "kg", quantity:,
        minimum_quantity: "0.001", quantity_step: "0.001", unit_price_cents: 0, line_total_cents: 0, price_rule: {})
    end

    def synthetic_staff(permission)
      staff = synthetic_user
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      membership.permissions.create!(shop: @shop, permission:, granted_by: @owner, granted_at: Time.current)
      session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
      [ staff, session, membership ]
    end

    def in_context(_actor, session, &block)
      Current.set(session:, shop_access: nil, shop_context_snapshot: nil, &block)
    end

    def input
      @items.map { |item| { order_item_id: item.id, quantity: item.quantity.to_s("F") } }
    end

    def snapshot
      input.map { |item| item.transform_keys(&:to_s) }.sort_by { |item| item.fetch("order_item_id") }
    end

    def event_attributes
      { shop_id: @shop.id, order_id: @order.id, actor_id: @owner.id, request_key: SecureRandom.uuid,
        action: "record", original_event_id: nil, items: snapshot }
    end

    def record(actor: @owner, order: @order, key: SecureRandom.uuid, items: input)
      BillingB2cHandover.record!(actor:, order_id: order.id, request_key: key, items:)
    end

    def correct(original, actor: @owner, key: SecureRandom.uuid, items: input)
      BillingB2cHandover.correct!(actor:, order_id: @order.id, request_key: key, original_event_id: original.id, items:)
    end

    def invalidate(original, actor: @owner, order: @order, key: SecureRandom.uuid)
      BillingB2cHandover.invalidate!(actor:, order_id: order.id, request_key: key, original_event_id: original.id)
    end

    def amend(original, actor: @owner, key: SecureRandom.uuid, reason: "attestation_error", items: input)
      BillingB2cHandover.amend!(actor:, order_id: @order.id, request_key: key,
        original_event_id: original.id, reason:, items:)
    end

    def events
      BillingB2cHandoverEvent.where(shop_id: @shop.id, order_id: @order.id)
    end

    def connection
      ActiveRecord::Base.connection
    end

    def database_time
      connection.select_value("SELECT clock_timestamp()")
    end

    def sql_insert(attributes)
      BillingB2cHandoverAccess.verify!
      columns = attributes.keys.map { |key| connection.quote_column_name(key) }.join(", ")
      values = attributes.map { |key, value| connection.quote(key == :items ? value.to_json : value) }.join(", ")
      connection.select_value("INSERT INTO public.billing_b2c_handover_events (#{columns}) VALUES (#{values}) RETURNING id")
    end

    def assert_database_append_only
      error = assert_raises(ActiveRecord::StatementInvalid) { yield }
      assert_equal "55000", error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
      assert_match(/B2C handover events are append-only/, error.cause.message)
    end

    def concurrently(&operation)
      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do |index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            ActsAsTenant.with_tenant(@shop) do
              Current.set(session: @session, shop_context_snapshot: nil, shop_access: nil) { operation.call(index) }
            end
          rescue StandardError => error
            error
          ensure
            Current.reset
            ActsAsTenant.current_tenant = nil
          end
        end
      end
      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { start << true }
      Timeout.timeout(20) { threads.map(&:value) }
    ensure
      threads&.each do |thread|
        thread.kill if thread.alive?
        thread.join
      end
    end
end

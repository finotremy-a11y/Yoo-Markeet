# Do not load Rails fixtures or schema maintenance outside the isolated laboratory.
unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1" && ENV["BILLING_B2B_SYNTHETIC_RETENTION_TEST"] == "1" &&
    ENV["ACTIVE_STORAGE_TEST_ROOT"].to_s != ""
  raise "B2B proof tests require the explicit isolated laboratory and private storage root"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require "timeout"

class BillingB2bDeliveryProofWorkflowTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  setup do
    @previous_billing_enabled = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    BillingB2bDeliveryProofAccess.verify!
    Current.reset
    @owner = synthetic_user(seller: true)
    @buyer = synthetic_user
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Synthetic proof shop")
    @session = @owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    ActsAsTenant.current_tenant = @shop
    Current.session = @session
    customer = @customer = ProfessionalCustomer.create!(name: "Épicerie synthétique")
    professional = { "customer_id" => customer.id, "name" => customer.name }
    point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
    slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
      ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
    @order = Order.create!(user: @buyer, fulfillment_slot: slot, professional_customer: customer,
      submission_key: SecureRandom.uuid, summary_digest: "synthetic",
      summary: { "point" => { "mode" => "pickup" }, "professional" => professional }, status: "delivered",
      fulfillment_confirmation_required: false, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
    product = Product.create!(name: "Synthetic item", unit_code: "kg", minimum_quantity: "0.001",
      quantity_step: "0.001", published: true)
    @item = @order.order_items.create!(product:, product_name: product.name, unit_code: "kg",
      quantity: "2.125", minimum_quantity: "0.001", quantity_step: "0.001",
      unit_price_cents: 0, line_total_cents: 0, price_rule: {})
    event = OrderEvent.create!(shop: @shop, order: @order, actor: @owner, session_id: @session.id,
      actor_role: "seller", action: "deliver", from_status: "ready", to_status: "delivered")
    @note = DeliveryNote.create!(shop: @shop, order: @order, order_event: event, professional_customer: customer,
      delivered_at: Time.current, snapshot: { "professional" => professional.deep_dup,
        "items" => [ { "id" => @item.id, "quantity" => "2.125" } ] })
    @actual = "2024-12-31T23:30:00.123456+01:00"
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_enabled
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "requires a private view and an authorized human review before returning the simulated proof" do
    proof = record
    assert_equal "Épicerie synthétique", proof.customer_name
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) { eligible }
    review = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    text = PDF::Reader.new(StringIO.new(review.bytes)).pages.map(&:text).join
    assert_includes text, "SIGNATURE FICTIVE TEST"
    assert_includes text, "CUSTOMER Épicerie synthétique"
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: review.view_event_id, request_key: SecureRandom.uuid)

    result = eligible
    assert_equal proof.id, result.id
    assert_equal @actual, result.actual_at.getlocal(result.actual_offset_seconds).iso8601(6)
    assert_equal 3600, result.actual_offset_seconds
    assert_equal [ @note.id ], BillingB2bDeliveryProofWorkflow.note_ids_in_period(
      start_at: Time.utc(2024, 12, 1), end_at: Time.utc(2025, 1, 1)).to_a.map(&:delivery_note_id)
  end

  test "idempotence preserves events and a later contest remains blocking" do
    key = SecureRandom.uuid
    proof = record(key:)
    assert_equal proof.id, record(key:).id
    assert_raises(BillingB2bDeliveryProofWorkflow::Conflict) { record(key:, actual: "2024-12-30T12:00:00Z") }
    view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    review_key = SecureRandom.uuid
    verification = BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: view.view_event_id,
      request_key: review_key)
    contest_key = SecureRandom.uuid
    contest = BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: contest_key)
    assert_equal contest.id, BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: contest_key).id
    assert_equal verification.id, BillingB2bDeliveryProofWorkflow.verify!(note: @note,
      view_event_id: view.view_event_id, request_key: review_key).id
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) { eligible }
  end

  test "customer name is frozen from the note rather than the mutable customer record" do
    proof = record
    @customer.update!(name: "Autre nom synthétique")
    view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    text = PDF::Reader.new(StringIO.new(view.bytes)).pages.map(&:text).join
    assert_includes text, "CUSTOMER Épicerie synthétique"
    refute_includes text, "Autre nom synthétique"
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: view.view_event_id, request_key: SecureRandom.uuid)
    assert_equal "Épicerie synthétique", eligible.customer_name
    assert_equal "Épicerie synthétique", proof.reload.customer_name
  end

  test "missing or conflicting customer snapshots reject proof creation" do
    snapshot = @note.snapshot.deep_dup
    snapshot.fetch("professional")["name"] = "Client synthétique différent"
    DeliveryNote.where(id: @note.id).update_all(snapshot:)
    @note.reload
    assert_raises(BillingB2bDeliveryProofWorkflow::Invalid) { record }

    snapshot.delete("professional")
    DeliveryNote.where(id: @note.id).update_all(snapshot:)
    @note.reload
    assert_raises(BillingB2bDeliveryProofWorkflow::Invalid) { record }
  end

  test "database rejects a proof with a customer name different from the source snapshots" do
    proof = record
    note, = another_note
    attributes = { shop_id: @shop.id, order_id: note.order_id, delivery_note_id: note.id,
      customer_name: "Client synthétique différent", actor_id: @owner.id, blob_id: proof.blob_id,
      request_key: SecureRandom.uuid, actual_at: proof.actual_at, actual_offset_seconds: proof.actual_offset_seconds,
      receiver: proof.receiver, location: proof.location, reservations: proof.reservations,
      byte_size: proof.byte_size, sha256: proof.sha256 }
    error = assert_raises(ActiveRecord::StatementInvalid) { BillingB2bDeliveryProof.insert_all!([ attributes ]) }
    assert_match(/invalid B2B proof source/, error.message)
  end

  test "proof has no foreign key or association to the professional customer" do
    proof = record
    refute proof.has_attribute?(:professional_customer_id)
    assert_nil BillingB2bDeliveryProof.reflect_on_association(:professional_customer)
    refute_includes ActiveRecord::Base.connection.foreign_keys(:billing_b2b_delivery_proofs).map(&:to_table),
      "professional_customers"

    at = Time.current
    DeliveryNote.where(id: @note.id).update_all(professional_customer_id: nil, anonymized_at: at,
      snapshot: { "items" => @note.snapshot.fetch("items") })
    Order.where(id: @order.id).update_all(professional_customer_id: nil, anonymized_at: at, user_id: nil,
      fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil)
    assert_equal "Épicerie synthétique", proof.reload.customer_name
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) { eligible }
  end

  test "rejects incomplete or excessive quantities and unknown review" do
    [ [], [ { order_item_id: @item.id, quantity: "2" } ],
      [ { order_item_id: @item.id, quantity: "2.126" } ] ].each do |items|
      assert_raises(BillingB2bDeliveryProofWorkflow::Invalid) { record(items:) }
    end
    record
    assert_raises(BillingB2bDeliveryProofWorkflow::Invalid) do
      BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: 9_223_372_036_854_775_807,
        request_key: SecureRandom.uuid)
    end
  end

  test "mutation refuses an outer transaction that could already hold locks in another order" do
    ApplicationRecord.transaction do
      assert_raises(BillingB2bDeliveryProofWorkflow::Invalid) { record }
    end
  end

  test "missing file, wrong tenant, no transaction and disabled opt-in fail closed" do
    proof = record
    view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: view.view_event_id, request_key: SecureRandom.uuid)
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) do
      BillingB2bDeliveryProofWorkflow.eligible!(note: @note)
    end

    other_owner = synthetic_user(seller: true)
    app = SellerApplication.create!(user: other_owner, status: "accepted")
    other = Shop.create!(user: other_owner, seller_application: app, name: "Other synthetic shop")
    ActsAsTenant.with_tenant(other) do
      assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) do
        ApplicationRecord.transaction { BillingB2bDeliveryProofWorkflow.eligible!(note: @note) }
      end
    end
    proof.blob.service.delete(proof.blob.key)
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) { eligible }
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] = "0"
    assert_not BillingB2bDeliveryProofWorkflow.enabled?
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) { eligible }
  ensure
    ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] = "1"
  end

  test "a B2C note cannot be used as proof" do
    order = Order.create!(user: @buyer, fulfillment_slot: @order.fulfillment_slot,
      submission_key: SecureRandom.uuid, summary_digest: "synthetic",
      summary: { "point" => { "mode" => "pickup" } }, status: "delivered",
      fulfillment_confirmation_required: false, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
    item = order.order_items.create!(product: @item.product, product_name: "Synthetic item", unit_code: "kg",
      quantity: "1", minimum_quantity: "0.001", quantity_step: "0.001",
      unit_price_cents: 0, line_total_cents: 0, price_rule: {})
    event = OrderEvent.create!(shop: @shop, order:, actor: @owner, session_id: @session.id,
      actor_role: "seller", action: "deliver", from_status: "ready", to_status: "delivered")
    note = DeliveryNote.create!(shop: @shop, order:, order_event: event, delivered_at: Time.current,
      snapshot: { "items" => [ { "id" => item.id, "quantity" => "1" } ] })
    assert_raises(BillingB2bDeliveryProofWorkflow::Invalid) do
      BillingB2bDeliveryProofWorkflow.record!(note:, actual_at: @actual, request_key: SecureRandom.uuid,
        items: [ { order_item_id: item.id, quantity: "1" } ])
    end
  end

  test "batch preloads database records and reports the failing note" do
    first = record
    first_view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: first_view.view_event_id, request_key: SecureRandom.uuid)
    second_note, second_item = another_note
    second = BillingB2bDeliveryProofWorkflow.record!(note: second_note, actual_at: @actual, request_key: SecureRandom.uuid,
      items: [ { order_item_id: second_item.id, quantity: "1" } ])
    second_view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: second_note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: second_note, view_event_id: second_view.view_event_id,
      request_key: SecureRandom.uuid)

    counts = []
    ApplicationRecord.uncached do
      ApplicationRecord.transaction do
        Shop.lock.find(@shop.id)
        notes = DeliveryNote.where(id: [ @note.id, second_note.id ]).order(:id).lock.to_a
        [ [ notes.first ], notes ].each do |selection|
          statements = []
          subscriber = ->(_name, _start, _finish, _id, payload) {
            statements << payload[:sql] if payload[:sql].match?(/\A\s*SELECT\b/i) && payload[:name] != "SCHEMA"
          }
          result = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
            BillingB2bDeliveryProofWorkflow.eligible_batch!(notes: selection)
          end
          assert_equal selection.map(&:id).sort, result.keys.sort
          counts << statements.length
        end
      end
    end
    assert_equal counts.first, counts.last
    assert_equal [ first.id, second.id ].sort, BillingB2bDeliveryProof.where(id: [ first.id, second.id ]).pluck(:id).sort

    BillingB2bDeliveryProofWorkflow.contest!(note: second_note, reason: "return", request_key: SecureRandom.uuid)
    error = assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) do
      ApplicationRecord.transaction do
        Shop.lock.find(@shop.id)
        notes = DeliveryNote.where(id: [ @note.id, second_note.id ]).order(:id).lock.to_a
        BillingB2bDeliveryProofWorkflow.eligible_batch!(notes:)
      end
    end
    assert_equal second_note.id, error.note_id
    assert_equal :contested, error.code
    ApplicationRecord.transaction do
      Shop.lock.find(@shop.id)
      notes = DeliveryNote.where(id: [ @note.id, second_note.id ]).order(:id).lock.to_a
      assert_equal [ @note.id ],
        BillingB2bDeliveryProofWorkflow.eligible_batch!(notes:, skip_ineligible: true).keys
    end
  end

  test "a collaborator without deliveries permission cannot record or verify" do
    staff = synthetic_user
    membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
    membership.permissions.create!(shop: @shop, permission: "orders", granted_by: @owner, granted_at: Time.current)
    session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    Current.set(session:) do
      assert_raises(Pundit::NotAuthorizedError) { record }
    end
    record
    view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    Current.set(session:) do
      assert_raises(Pundit::NotAuthorizedError) do
        BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: view.view_event_id, request_key: SecureRandom.uuid)
      end
    end
  end

  test "proof lines and events reject database updates and deletes" do
    proof = record
    view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: view.view_event_id, request_key: SecureRandom.uuid)
    assert_raises(ActiveRecord::StatementInvalid) { BillingB2bDeliveryProof.where(id: proof.id).update_all(receiver: "changed") }
    assert_raises(ActiveRecord::StatementInvalid) { BillingB2bDeliveryProofItem.where(proof_id: proof.id).delete_all }
    assert_raises(ActiveRecord::StatementInvalid) { BillingB2bDeliveryProofEvent.where(proof_id: proof.id).delete_all }
    assert_raises(ActiveRecord::StatementInvalid) do
      ActiveStorage::Attachment.where(record_type: "BillingB2bDeliveryProof", record_id: proof.id).delete_all
    end
    assert_raises(ActiveRecord::StatementInvalid) { ActiveStorage::Blob.where(id: proof.blob_id).update_all(filename: "changed") }
  end

  test "database rejects foreign order lines and unknown event types" do
    proof = record
    _, foreign_item = another_note
    identity = { shop_id: @shop.id, order_id: @order.id, delivery_note_id: @note.id, proof_id: proof.id }
    assert_raises(ActiveRecord::StatementInvalid) do
      BillingB2bDeliveryProofItem.insert_all!([ identity.merge(order_item_id: foreign_item.id, quantity: "1",
        created_at: Time.current) ])
    end
    assert_raises(ActiveRecord::StatementInvalid) do
      BillingB2bDeliveryProofEvent.insert_all!([ identity.merge(actor_id: @owner.id, action: "unknown",
        event_method: "unknown", request_key: SecureRandom.uuid, created_at: Time.current) ])
    end
  end

  test "a model event cannot be created outside the authorized workflow" do
    proof = record
    assert_raises(Pundit::NotAuthorizedError) do
      BillingB2bDeliveryProofEvent.create!(shop_id: @shop.id, order_id: @order.id,
        delivery_note_id: @note.id, proof_id: proof.id, actor_id: @owner.id,
        action: "view", event_method: "private_view_test", request_key: SecureRandom.uuid)
    end
  end

  test "a concurrent contest waits for the shop and note locks held by eligibility" do
    record
    view = BillingB2bDeliveryProofWorkflow.read_for_review!(note: @note, request_key: SecureRandom.uuid)
    BillingB2bDeliveryProofWorkflow.verify!(note: @note, view_event_id: view.view_event_id, request_key: SecureRandom.uuid)
    started = Queue.new
    finished = Queue.new
    worker = nil

    ApplicationRecord.transaction do
      Shop.lock.find(@shop.id)
      note = DeliveryNote.lock.find(@note.id)
      assert BillingB2bDeliveryProofWorkflow.eligible!(note:)
      worker = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ActsAsTenant.with_tenant(@shop) do
            Current.set(session: @session) do
              started << true
              BillingB2bDeliveryProofWorkflow.contest!(note: @note, reason: "return", request_key: SecureRandom.uuid)
              finished << :ok
            end
          end
        end
      rescue StandardError => error
        finished << error
      end
      Timeout.timeout(5) { started.pop }
      assert_raises(Timeout::Error) { Timeout.timeout(0.2) { finished.pop } }
    end
    assert_equal :ok, Timeout.timeout(5) { finished.pop }
    assert_raises(BillingB2bDeliveryProofWorkflow::Ineligible) { eligible }
  ensure
    worker&.join(5)
  end

  private
    def synthetic_user(seller: false)
      User.create!(email_address: "b2b-proof-#{SecureRandom.uuid}@example.com", password: "synthetic-password",
        email_verified_at: Time.current, seller:)
    end

    def record(key: SecureRandom.uuid, actual: @actual, items: [ { order_item_id: @item.id, quantity: "2.125" } ])
      BillingB2bDeliveryProofWorkflow.record!(note: @note, actual_at: actual, items:, request_key: key)
    end

    def another_note
      professional = { "customer_id" => @customer.id, "name" => @customer.name }
      order = Order.create!(user: @buyer, fulfillment_slot: @order.fulfillment_slot, professional_customer: @customer,
        submission_key: SecureRandom.uuid, summary_digest: "synthetic",
        summary: { "point" => { "mode" => "pickup" }, "professional" => professional }, status: "delivered",
        fulfillment_confirmation_required: false, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      item = order.order_items.create!(product: @item.product, product_name: "Synthetic item", unit_code: "kg",
        quantity: "1", minimum_quantity: "0.001", quantity_step: "0.001",
        unit_price_cents: 0, line_total_cents: 0, price_rule: {})
      event = OrderEvent.create!(shop: @shop, order:, actor: @owner, session_id: @session.id,
        actor_role: "seller", action: "deliver", from_status: "ready", to_status: "delivered")
      note = DeliveryNote.create!(shop: @shop, order:, order_event: event, professional_customer: @customer,
        delivered_at: Time.current, snapshot: { "professional" => professional.deep_dup,
          "items" => [ { "id" => item.id, "quantity" => "1" } ] })
      [ note, item ]
    end

    def eligible
      ApplicationRecord.transaction do
        Shop.lock.find(@shop.id)
        note = DeliveryNote.lock.find(@note.id)
        BillingB2bDeliveryProofWorkflow.eligible!(note:)
      end
    end
end

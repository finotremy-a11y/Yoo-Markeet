require "test_helper"

class OrderSubmissionTest < ActiveSupport::TestCase
  setup do
    @seller = users(:one)
    @seller.update!(seller: true)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Order shop")
    @buyer = User.create!(email_address: "order-buyer@example.com", password: "password", email_verified_at: Time.current)
    @other = User.create!(email_address: "order-other@example.com", password: "password", email_verified_at: Time.current)
    @seller_session = @seller.sessions.create!
    @buyer_session = @buyer.sessions.create!
    @other_session = @other.sessions.create!
    Current.session = @seller_session
    ActsAsTenant.with_tenant(@shop) do
      @products = 2.times.map do |index|
        product = Product.create!(name: "Product #{index}", unit_code: "kg", minimum_quantity: "0.5",
          quantity_step: "0.5", published: true)
        ProductPricing.replace_rules!(product: product, actor: @seller, values: { "base" => "2.01" })
        ProductInventory.adjust!(product: product, quantity: "3", movement_type: "receipt", reason: "Receipt", actor: @seller)
        product
      end
      @point = FulfillmentPoint.create!(name: "Farm", mode: "pickup", location: "Address", fee_cents: 50)
      @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 2)
      @cart = Cart.create!(user: @buyer)
      @cart.cart_items.create!(product: @products.first, quantity: "0.5")
    end
    Current.session = @buyer_session
  end

  teardown { Current.reset }

  test "submission freezes exact data, reserves stock and capacity, and replays without another reservation" do
    ActsAsTenant.with_tenant(@shop) do
      preview = prepare
      order = submit(preview)
      line = order.order_items.sole
      assert_equal 101, line.line_total_cents
      assert_equal 201, line.unit_price_cents
      assert_equal BigDecimal("0.5"), line.quantity
      assert_equal BigDecimal("0.5"), line.minimum_quantity
      assert_equal "kg", line.unit_code
      assert_equal "Farm", order.summary.fetch("point").fetch("name")
      assert_equal [ 101, 50, 151 ], [ order.subtotal_cents, order.fee_cents, order.total_cents ]
      assert_equal "pending", order.payment_status
      assert_equal @buyer.id, line.stock_reservation.actor_id
      assert_equal BigDecimal("0.5"), @products.first.inventory.reload.reserved_quantity
      assert_empty @cart.cart_items.reload
      assert_equal order.id, submit(preview).id
      assert_equal 1, Order.count
      assert_equal 1, StockReservation.count
      assert_equal 1, StockMovement.where(movement_type: "reservation").count
      assert_raises(ActiveRecord::RecordNotSaved) { line.update!(unit_price_cents: 1) }
      assert_raises(ActiveRecord::RecordNotSaved) { order.update!(total_cents: 1) }
    end
  end

  test "submission freezes fiscal price and discount data without changing it on later tariff replacement" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      product = @products.first
      @point.update!(fee_price_basis: "ht")
      product.update!(tax_rate_percent: BigDecimal("5.5"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "3.00", "base_discount_ht" => "1.00"
      })

      Current.session = @buyer_session
      order = submit(prepare)
      line = order.order_items.sole
      fiscal = line.price_rule.fetch("fiscal")
      assert_equal 300, fiscal.fetch("gross_unit_ht_cents")
      assert_equal 100, fiscal.fetch("discount_unit_ht_cents")
      assert_equal BigDecimal("5.5"), line.tax_rate_percent
      assert_equal "ht", order.fee_price_basis
      assert_equal "ht", order.summary.fetch("fee_price_basis")
      assert_equal fiscal, order.summary.fetch("items").sole.fetch("price_rule").fetch("fiscal")

      Current.session = @seller_session
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "2.50", "base_basis" => "ht", "base_gross_ht" => "3.50", "base_discount_ht" => "1.00"
      })
      assert_equal 200, line.reload.unit_price_cents
      assert_equal fiscal, line.price_rule.fetch("fiscal")
      assert_equal fiscal, order.reload.summary.fetch("items").sole.fetch("price_rule").fetch("fiscal")
    end
  end

  test "unreconstructible TTC line totals block preview without creating an order" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      product = @products.first
      product.update!(tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
      ProductPricing.replace_rules!(product:, actor: @seller, values: {
        "base" => "0.06", "base_basis" => "ttc", "base_gross_ht" => "0.05"
      })
      Current.session = @buyer_session

      error = assert_raises(OrderSubmission::FiscalPriceUnreconstructible) { prepare }
      assert_equal 3, error.announced_cents
      assert_equal 4, error.reconstructed_cents
      assert_empty Order.all
      assert_empty StockReservation.all
      assert_equal 1, @cart.cart_items.count
    end
  end

  test "unallocatable fees block preview and submission with or without fiscal confirmation" do
    previous_flag = Rails.configuration.x.fiscal_confirmation_enabled
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      @point.update!(fee_price_basis: "ht")
      @products.zip(%w[5.5 10]).each do |product, rate|
        product.update!(tax_rate_percent: BigDecimal(rate), tax_treatment: "taxable")
        ProductPricing.replace_rules!(product:, actor: @seller, values: {
          "base" => "2.00", "base_basis" => "ht", "base_gross_ht" => "2.00"
        })
      end
      @cart.cart_items.create!(product: @products.last, quantity: "0.5")
      Current.session = @buyer_session
      preview = prepare

      Current.session = @seller_session
      @products.each do |product|
        ProductPricing.replace_rules!(product:, actor: @seller, values: {
          "base" => "0.00", "base_basis" => "ht", "base_gross_ht" => "0.00", "base_discount_ht" => "0.00"
        })
      end
      Current.session = @buyer_session
      [ false, true ].each do |enabled|
        Rails.configuration.x.fiscal_confirmation_enabled = enabled
        [ -> { prepare }, -> { submit(preview) } ].each do |operation|
          error = assert_raises(OrderSubmission::FiscalDataUnavailable, &operation)
          assert_equal :zero_fee_allocation_bases, error.cause.code
        end
      end
      assert_empty Order.all
      assert_empty StockReservation.all
      assert_equal 2, @cart.cart_items.count
    end
  ensure
    Rails.configuration.x.fiscal_confirmation_enabled = previous_flag
  end

  test "owner, verified email, live session and tenant are required for preparation and replay" do
    preview = nil
    ActsAsTenant.with_tenant(@shop) do
      preview = prepare
      order = submit(preview)
      Current.session = @other_session
      assert_raises(Pundit::NotAuthorizedError) { submit(preview) }
      assert_raises(Pundit::NotAuthorizedError) { prepare }
      Current.session = @buyer_session
      @buyer.update!(email_verified_at: nil)
      assert_raises(Pundit::NotAuthorizedError) { submit(preview) }
      @buyer.update!(email_verified_at: Time.current)
      @buyer_session.destroy!
      assert_raises(Pundit::NotAuthorizedError) { submit(preview) }
      assert_equal order.id, Order.sole.id
    end
    assert_raises(Pundit::NotAuthorizedError) { submit(preview) }
  end

  test "generic reservation and transitions cannot be driven by a buyer or used on an order line" do
    ActsAsTenant.with_tenant(@shop) do
      order = submit(prepare)
      reservation = order.order_items.sole.stock_reservation
      assert_raises(Pundit::NotAuthorizedError) do
        StockReservation.reserve!(product: @products.first, quantity: "0.5", idempotency_key: "free-key", actor: @buyer)
      end
      assert_raises(Pundit::NotAuthorizedError) { reservation.transition!(to: "released", actor: @buyer) }
      Current.session = @seller_session
      assert_raises(Pundit::NotAuthorizedError) { reservation.transition!(to: "released", actor: @seller) }
      assert_raises(ArgumentError) do
        StockReservation.reserve!(product: @products.first, quantity: "0.5",
          idempotency_key: reservation.idempotency_key, actor: @seller)
      end
      assert_equal "reserved", reservation.reload.status
    end
  end

  test "generic seller replay never returns another actor's reservation" do
    ActsAsTenant.with_tenant(@shop) do
      Current.session = @seller_session
      reservation = StockReservation.reserve!(product: @products.first, quantity: "0.5",
        idempotency_key: "seller-reservation", actor: @seller)
      StockReservation.where(id: reservation.id).update_all(actor_id: @buyer.id)
      assert_raises(ArgumentError) do
        StockReservation.reserve!(product: @products.first, quantity: "0.5",
          idempotency_key: "seller-reservation", actor: @seller)
      end
      @seller_session.destroy!
      assert_raises(Pundit::NotAuthorizedError) { reservation.transition!(to: "released", actor: @seller) }
    end
  end

  test "reusing a signed operation identity with different data is rejected" do
    ActsAsTenant.with_tenant(@shop) do
      preview = prepare
      submit(preview)
      verifier = Rails.application.message_verifier(OrderSubmission::PURPOSE)
      payload = verifier.verified(preview.fetch(:token), purpose: OrderSubmission::PURPOSE)
      payload.fetch("summary")["fee_cents"] = 999
      different_token = verifier.generate(payload, purpose: OrderSubmission::PURPOSE)
      assert_raises(OrderSubmission::InvalidConfirmation) do
        OrderSubmission.call(actor: @buyer, accepted_token: different_token)
      end
      assert_equal 1, Order.count
      assert_equal 1, StockReservation.count
    end
  end

  test "composite foreign keys reject cross shop slots and mismatched reservation products" do
    other_seller = users(:two)
    other_seller.update!(seller: true)
    application = SellerApplication.create!(user: other_seller, status: "accepted")
    other_shop = Shop.create!(user: other_seller, seller_application: application, name: "Other")
    other_slot = ActsAsTenant.with_tenant(other_shop) do
      point = FulfillmentPoint.create!(name: "Other", mode: "pickup", location: "Other")
      point.fulfillment_slots.create!(shop: other_shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 1)
    end
    ActsAsTenant.with_tenant(@shop) do
      order = submit(prepare)
      assert_raises(ActiveRecord::InvalidForeignKey) do
        Order.transaction(requires_new: true) { Order.where(id: order.id).update_all(fulfillment_slot_id: other_slot.id) }
      end
      line = order.order_items.sole
      assert_raises(ActiveRecord::InvalidForeignKey) do
        OrderItem.transaction(requires_new: true) { OrderItem.where(id: line.id).update_all(product_id: @products.last.id) }
      end
      assert_equal @products.first.id, line.reload.product_id
    end
  end

  test "changed cart, price, point or slot requires a new confirmation" do
    ActsAsTenant.with_tenant(@shop) do
      preview = prepare
      @cart.cart_items.sole.update!(quantity: "1")
      assert_raises(OrderSubmission::Changed) { submit(preview) }
      preview = prepare
      Current.session = @seller_session
      ProductPricing.replace_rules!(product: @products.first, actor: @seller, values: { "base" => "3.00" })
      Current.session = @buyer_session
      assert_raises(OrderSubmission::Changed) { submit(preview) }
      preview = prepare
      @point.update!(fee_cents: 100)
      assert_raises(OrderSubmission::Changed) { submit(preview) }
      preview = prepare
      @slot.update!(starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour)
      assert_raises(OrderSubmission::Changed) { submit(preview) }
      assert_empty Order.all
      assert_empty StockReservation.all
    end
  end

  test "no partial reservation when a later line has insufficient stock" do
    ActsAsTenant.with_tenant(@shop) do
      @cart.cart_items.create!(product: @products.last, quantity: "3.5")
      preview = prepare
      Order.transaction do
        assert_raises(OrderSubmission::Unavailable) { submit(preview) }
      end
      assert_empty Order.all
      assert_empty OrderItem.all
      assert_empty StockReservation.all
      assert_equal [ BigDecimal("0"), BigDecimal("0") ], @products.map { |p| p.inventory.reload.reserved_quantity }
      assert_equal 2, @cart.cart_items.count
    end
  end

  test "an error after reserving a line rolls back even if the caller rescues inside a transaction" do
    ActsAsTenant.with_tenant(@shop) do
      @cart.cart_items.create!(product: @products.last, quantity: "1")
      preview = prepare
      service = OrderSubmission.new(@buyer)
      service.singleton_class.prepend(Module.new do
        def reserve_line!(item, inventory)
          @reservation_attempts = @reservation_attempts.to_i + 1
          raise OrderSubmission::Unavailable if @reservation_attempts == 2

          super
        end
      end)
      Order.transaction do
        assert_raises(OrderSubmission::Unavailable) { service.submit!(preview.fetch(:token)) }
      end
      assert_empty Order.all
      assert_empty OrderItem.all
      assert_empty StockReservation.all
      assert_empty StockMovement.where(movement_type: "reservation")
      assert_equal BigDecimal("0"), @products.first.inventory.reload.reserved_quantity
      assert_equal 2, @cart.cart_items.count
    end
  end

  test "closed slot, unavailable product, full slot and invalid token cannot create orders" do
    ActsAsTenant.with_tenant(@shop) do
      preview = prepare
      @slot.update!(active: false)
      assert_raises(OrderSubmission::Unavailable) { submit(preview) }
      @slot.update!(active: true)
      @products.first.update!(available: false)
      assert_raises(OrderSubmission::Unavailable) { submit(preview) }
      @products.first.update!(available: true)
      assert_raises(OrderSubmission::InvalidConfirmation) { OrderSubmission.call(actor: @buyer, accepted_token: "invalid") }
      @slot.update!(capacity: 1)
      submit(prepare)
      @cart.cart_items.create!(product: @products.first, quantity: "0.5")
      assert_raises(OrderSubmission::Unavailable) { submit(prepare) }
      assert_equal 1, Order.count
      assert_equal 1, StockReservation.count
    end
  end

  test "a deadline reached after preparation leaves stock and capacity untouched" do
    ActsAsTenant.with_tenant(@shop) do
      preview = prepare
      travel_to(@slot.reload.closes_at, with_usec: true) do
        assert_raises(OrderSubmission::Unavailable) { submit(preview) }
      end
      assert_empty Order.all
      assert_empty StockReservation.all
      assert_equal BigDecimal("0"), @products.first.inventory.reload.reserved_quantity
    end
  end

  private
    def prepare
      OrderSubmission.prepare!(actor: @buyer, cart_id: @cart.id, slot_id: @slot.id)
    end

    def submit(preview)
      OrderSubmission.call(actor: @buyer, accepted_token: preview.fetch(:token))
    end
end

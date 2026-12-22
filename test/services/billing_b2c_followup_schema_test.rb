unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_FOLLOWUP_SCHEMA_TEST"] == "1"
  raise "B2C follow-up schema tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"

class BillingB2cFollowupSchemaTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  setup do
    @owner = User.create!(email_address: "followup-#{SecureRandom.uuid}@example.test",
      password: "synthetic-password", email_verified_at: Time.current, seller: true)
    buyer = User.create!(email_address: "followup-#{SecureRandom.uuid}@example.test",
      password: "synthetic-password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Synthetic follow-up")
    ActsAsTenant.current_tenant = @shop
    point = FulfillmentPoint.create!(name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
    slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
      ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
    @order = Order.create!(user: buyer, fulfillment_slot: slot, submission_key: SecureRandom.uuid,
      summary_digest: "synthetic", summary: { "point" => { "mode" => "pickup" } },
      status: "ready", fulfillment_confirmation_required: false, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
    product = Product.create!(name: "Synthetic product", unit_code: "kg", minimum_quantity: "0.001",
      quantity_step: "0.001", published: true)
    item = @order.order_items.create!(product:, product_name: product.name, unit_code: "kg", quantity: "1",
      minimum_quantity: "0.001", quantity_step: "0.001", unit_price_cents: 0, line_total_cents: 0, price_rule: {})
    @handover_id = connection.select_value(<<~SQL).to_i
      INSERT INTO public.billing_b2c_handover_events
        (shop_id, order_id, actor_id, request_key, action, items)
      VALUES (#{@shop.id}, #{@order.id}, #{@owner.id}, #{connection.quote(SecureRandom.uuid)}, 'record',
        #{connection.quote([ { order_item_id: item.id, quantity: "1.0" } ].to_json)}::jsonb)
      RETURNING id
    SQL
    @followup_id = insert_followup
    @evaluation_id = insert_evaluation
  end

  teardown do
    ActsAsTenant.current_tenant = nil
  end

  test "independent writer cannot mutate or truncate either append-only table" do
    {
      "billing_b2c_followups" => @followup_id,
      "billing_b2c_followup_evaluations" => @evaluation_id
    }.each do |table, id|
      before = connection.exec_query("SELECT * FROM public.#{table} WHERE id = #{id}").to_a
      as_role("billing_followup_trigger_writer") do
        assert connection.select_value("SELECT has_table_privilege(current_user, 'public.#{table}', 'UPDATE,DELETE,TRUNCATE')")
        assert_rejected("42501") { connection.execute("ALTER TABLE public.#{table} DISABLE TRIGGER ALL") }
        assert_rejected("55000") { connection.execute("UPDATE public.#{table} SET created_at = created_at WHERE id = #{id}") }
        assert_rejected("55000") { connection.execute("DELETE FROM public.#{table} WHERE id = #{id}") }
        truncate_tables = table == "billing_b2c_followups" ? "#{table}, public.billing_b2c_followup_evaluations" : table
        assert_rejected("55000") { connection.execute("TRUNCATE public.#{truncate_tables}") }
        assert_rejected("55000") do
          connection.execute("INSERT INTO public.#{table} SELECT * FROM public.#{table} WHERE id = #{id} " \
            "ON CONFLICT (id) DO UPDATE SET created_at = EXCLUDED.created_at")
        end
      end
      assert_equal before, connection.exec_query("SELECT * FROM public.#{table} WHERE id = #{id}").to_a
    end
  end

  test "application role cannot mutate either table" do
    %w[billing_b2c_followups billing_b2c_followup_evaluations].each do |table|
      as_role("billing_app") do
        %w[UPDATE DELETE TRUNCATE].each do |privilege|
          refute connection.select_value("SELECT has_table_privilege(current_user, 'public.#{table}', '#{privilege}')")
        end
        assert_rejected("42501") { connection.execute("TRUNCATE public.#{table}") }
      end
    end
  end

  test "server timestamps override supplied values and all triggers are always enabled" do
    from = connection.select_value("SELECT clock_timestamp()")
    id = connection.exec_query(<<~SQL).rows.first.first.to_i
      INSERT INTO public.billing_b2c_followup_evaluations
        (shop_id, order_id, followup_id, handover_event_id, actor_id, request_key, request_digest, result, blocker_codes, created_at)
      VALUES (#{@shop.id}, #{@order.id}, #{@followup_id}, #{@handover_id}, #{@owner.id},
        #{connection.quote(SecureRandom.uuid)}, #{connection.quote("a" * 64)}, 'eligible', ARRAY[]::text[], '2000-01-01')
      RETURNING id
    SQL
    value = connection.select_value("SELECT created_at FROM public.billing_b2c_followup_evaluations WHERE id = #{id}")
    assert_operator value, :>=, from
    assert_operator value, :<=, connection.select_value("SELECT clock_timestamp()")
    count = connection.select_value(<<~SQL).to_i
      SELECT count(*) FROM pg_catalog.pg_trigger t
      JOIN pg_catalog.pg_class c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
      WHERE n.nspname = 'public'
        AND c.relname IN ('billing_b2c_followups', 'billing_b2c_followup_evaluations')
        AND NOT t.tgisinternal AND t.tgenabled = 'A'
    SQL
    assert_equal 6, count
  end

  test "result constraints accept only the closed result and blocker combinations" do
    insert_evaluation(result: "eligible", blockers: "ARRAY[]::text[]")
    insert_evaluation(result: "not_requested", blockers: "ARRAY[]::text[]")
    [
      [ "unknown", "ARRAY[]::text[]" ],
      [ "blocked", "ARRAY[]::text[]" ],
      [ "eligible", "ARRAY['technical']::text[]" ],
      [ "blocked", "ARRAY['unknown']::text[]" ],
      [ "blocked", "ARRAY['technical', NULL]::text[]" ],
      [ "blocked", "ARRAY[['technical']]::text[]" ],
      [ "blocked", "array_fill('technical'::text, ARRAY[11])" ]
    ].each do |result, blockers|
      assert_rejected("23514") { insert_evaluation(result:, blockers:) }
    end
    assert_rejected("23514") { insert_evaluation(digest: "not-a-digest") }
  end

  test "composite identities and request keys reject inconsistent references" do
    assert_rejected("23505") { insert_followup }
    other_owner = User.create!(email_address: "followup-#{SecureRandom.uuid}@example.test",
      password: "synthetic-password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Other synthetic shop")
    assert_rejected("23503") { insert_evaluation(shop_id: other_shop.id) }
    key = SecureRandom.uuid
    insert_evaluation(key:)
    assert_rejected("23505") { insert_evaluation(key:) }
  end

  private
    def connection
      ActiveRecord::Base.connection
    end

    def insert_followup
      connection.exec_query(<<~SQL).rows.first.first.to_i
        INSERT INTO public.billing_b2c_followups (shop_id, order_id, handover_event_id)
        VALUES (#{@shop.id}, #{@order.id}, #{@handover_id}) RETURNING id
      SQL
    end

    def insert_evaluation(result: "blocked", blockers: "ARRAY['technical']::text[]",
                          digest: "a" * 64, shop_id: @shop.id, key: SecureRandom.uuid)
      connection.exec_query(<<~SQL).rows.first.first.to_i
        INSERT INTO public.billing_b2c_followup_evaluations
          (shop_id, order_id, followup_id, handover_event_id, actor_id, request_key, request_digest, result, blocker_codes)
        VALUES (#{shop_id}, #{@order.id}, #{@followup_id}, #{@handover_id}, #{@owner.id},
          #{connection.quote(key)}, #{connection.quote(digest)}, #{connection.quote(result)}, #{blockers}) RETURNING id
      SQL
    end

    def as_role(role)
      connection.execute("SET ROLE #{connection.quote_table_name(role)}")
      yield
    ensure
      connection.execute("RESET ROLE")
    end

    def assert_rejected(sqlstate)
      error = assert_raises(ActiveRecord::StatementInvalid) { yield }
      assert_equal sqlstate, error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
    end
end

unless ENV["RAILS_ENV"] == "test" && ENV["BILLING_ISOLATED_TEST"] == "1" &&
    ENV["BILLING_B2C_CREDIT_WORKFLOW_TEST"] == "1"
  raise "B2C credit tests require the explicit disposable isolated runner"
end
require_relative "../../config/environment"
require_relative "../../lib/billing_isolated_schema_guard"
BillingIsolatedSchemaGuard.verify!
require "test_helper"
require_relative "../support/billing_issuer_assignment_stub"
require "timeout"

class BillingB2cCreditWorkflowTest < ActiveSupport::TestCase
  include BillingIssuerAssignmentStub
  self.fixture_table_names = []
  self.use_transactional_tests = false
  parallelize(workers: 1)

  TRANSLATIONS = {
    invoicing: {
      b2c_test_invoice: {
        marker: "TEST — NON VALABLE", notice: "Document de test.",
        title: "Facture %{number}", home_delivery: "Livraison", pickup: "Retrait",
        item: "%{name} %{quantity} %{amount}", fee: "Frais %{amount}",
        tax: "TVA %{rate} %{base} %{tax}", total: "Total %{amount}"
      },
      b2c_test_credit: {
        marker: "AVOIR B2C — TEST — NON VALABLE", notice: "Document de test.",
        title: "Avoir %{number}", invoice: "Facture %{number}",
        goods_returned: "Reprise totale des biens", goods_not_delivered: "Non-remise totale des biens",
        item: "%{name} %{quantity} %{amount}", fee: "Frais %{amount}",
        tax: "TVA %{rate} %{base} %{tax}", total: "Total %{amount}"
      }
    }
  }.freeze

  setup do
    BillingIsolatedSchemaGuard.verify!
    Current.reset
    ActsAsTenant.current_tenant = nil
    @flags = %w[BILLING_B2C_INVOICE_WORKFLOW_TEST BILLING_B2C_HANDOVER_TEST BILLING_B2C_CHECKOUT_TEST
      BILLING_B2C_FISCAL_CALCULATION_TEST].to_h { |key| [ key, ENV[key] ] }
    @flags.each_key { |key| ENV[key] = "1" }
    @billing = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    I18n.backend.store_translations(:fr, TRANSLATIONS)
    @seller = user(seller: true)
    @buyer = user
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Synthetic farm")
    @session = @seller.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    scoped do
      @issuer = BillingIssuer.create!(shop: @shop, legal_reference: "SYNTHETIC-#{SecureRandom.uuid}",
        legal_identity: { "name" => "Synthetic issuer", "address" => "Synthetic address" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: @issuer)
      @order_id, @handover = create_source!
      @invoice = create_invoice!
    end
  end

  teardown do
    @flags&.each { |key, value| ENV[key] = value }
    Rails.configuration.x.billing_enabled = @billing
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "total return is archived once without reading or writing payment data" do
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql].to_s }
    key = SecureRandom.uuid
    credit = nil
    scoped do
      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { credit = issue(key:) }
      assert_equal @invoice.amount_cents, credit.amount_cents
      assert_equal @invoice.fiscal_snapshot, credit.fiscal_snapshot
      assert_equal @invoice.number + 1, credit.number
      assert_equal credit.id, issue(key:).id
      bytes = read_credit
      assert_equal BillingDocumentFile.find_by!(billing_document_id: credit.id).verified_bytes!, bytes
      pages = PDF::Reader.new(StringIO.new(bytes)).pages
      assert pages.any?
      assert pages.all? { |page| page.text.include?(I18n.t("invoicing.b2c_test_credit.marker", locale: :fr)) }
      assert_equal 1, BillingDocument.where(original_invoice_id: @invoice.id).count
    end
    assert_empty statements.grep(/payment_status|order_payment_records/i)
    assert_empty statements.grep(/SELECT\s+"orders"\.\*/i)
  end

  test "refuses a different issuer for a total credit without consuming a number" do
    other_issuer = create_other_billing_issuer!
    other_number = ActsAsTenant.with_tenant(other_issuer.shop) { other_issuer.reload.next_number }
    scoped do
      before_number = @issuer.reload.next_number
      with_issuer_assignment(shop: @shop, issuer: other_issuer) do
        error = assert_raises(BillingWorkflow::Invalid) { issue }
        assert_equal :issuer_mismatch, error.code
      end
      assert_equal before_number, @issuer.reload.next_number
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    end
    ActsAsTenant.with_tenant(other_issuer.shop) { assert_equal other_number, other_issuer.reload.next_number }
  end

  test "a partial post invoice correction preserves the invoice and cannot issue a total credit" do
    scoped do
      original = @invoice.attributes.deep_dup
      original_file = BillingDocumentFile.find_by!(billing_document_id: @invoice.id).verified_bytes!
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      item_id = @handover.items.sole.fetch("order_item_id")
      key = SecureRandom.uuid
      arguments = { actor: @seller, order_id: @order_id, original_event_id: withdrawal.id,
        reason: "goods_returned", items: [ { order_item_id: item_id, quantity: "1" } ], request_key: key }
      statements = []
      subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql].to_s }
      event = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        BillingB2cHandover.amend!(**arguments)
      end
      assert_empty statements.grep(/\b(?:payment\w*|order_payment_records)\b/i)
      assert_equal "1.0", event.items.sole.fetch("quantity")
      assert_equal event.id, BillingB2cHandover.amend!(**arguments).id
      assert_raises(BillingB2cHandover::Conflict) do
        BillingB2cHandover.amend!(**arguments.merge(items: [ { order_item_id: item_id, quantity: "2" } ]))
      end
      assert_not event.active?
      assert_equal original, @invoice.reload.attributes
      assert_equal original_file, BillingB2cInvoiceWorkflow.read!(actor: @seller, order_id: @order_id)
      assert_raises(BillingB2cCreditWorkflow::Invalid) { issue }
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    end
  end

  test "post invoice correction requires the linked original and refuses pre invoice reason" do
    scoped do
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      items = @handover.items.map { |item| { order_item_id: item.fetch("order_item_id"), quantity: item.fetch("quantity") } }
      assert_raises(BillingB2cHandover::Conflict) do
        BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
          original_event_id: withdrawal.id, reason: "attestation_error", items:)
      end
      assert_raises(BillingB2cHandover::Invalid) do
        BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
          original_event_id: withdrawal.id, reason: "goods_not_delivered",
          items: [ items.sole.merge(quantity: "3") ])
      end
      assert_equal 2, BillingB2cHandoverEvent.where(order_id: @order_id).count
    end
  end

  test "post invoice correction refuses an ambiguous invoice archive" do
    scoped do
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      content = "synthetic specimen".b
      BillingDocumentFile.insert_all!([ { shop_id: @shop.id, billing_document_id: @invoice.id,
        kind: "specimen_pdf", media_type: "application/pdf", content:, byte_size: content.bytesize,
        sha256: Digest::SHA256.hexdigest(content), created_at: Time.current } ])
      items = @handover.items.map { |item| { order_item_id: item.fetch("order_item_id"), quantity: item.fetch("quantity") } }
      assert_raises(BillingB2cHandover::Conflict) do
        BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
          original_event_id: withdrawal.id, reason: "goods_returned", items:)
      end
      assert_equal 2, BillingB2cHandoverEvent.where(order_id: @order_id).count
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    end
  end

  test "successive partial credits use declared quantities and preserve the original invoice" do
    skip "Partial credit issuance is disabled pending SQL guard verification"
    scoped do
      before_invoice = @invoice.attributes.deep_dup
      before_file = BillingDocumentFile.find_by!(billing_document_id: @invoice.id).verified_bytes!
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      item_id = @handover.items.sole.fetch("order_item_id")
      item = { order_item_id: item_id, quantity: "1" }
      first_event = BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
        original_event_id: withdrawal.id, reason: "goods_returned", items: [ item ])
      key = SecureRandom.uuid
      first = BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
        request_key: key, handover_event_id: first_event.id, lines: [ item ])
      assert_equal 120, first.amount_cents
      assert_equal first.id, BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id,
        invoice_id: @invoice.id, request_key: key, handover_event_id: first_event.id, lines: [ item ]).id
      assert_raises(BillingB2cCreditWorkflow::Invalid) do
        BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
          request_key: SecureRandom.uuid, handover_event_id: first_event.id, lines: [ item ])
      end
      second_event = BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
        original_event_id: first_event.id, reason: "goods_returned", items: [ item ])
      fee_key = @invoice.fiscal_snapshot.fetch("fees").sole.fetch("allocation_key")
      second = BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
        request_key: SecureRandom.uuid, handover_event_id: second_event.id, lines: [ item ],
        fees: [ { allocation_key: fee_key, commercial_cents: 120 } ])
      assert_equal 240, second.amount_cents
      assert_equal @invoice.amount_cents, first.amount_cents + second.amount_cents
      assert_equal 2, BillingDocument.where(original_invoice_id: @invoice.id).count
      assert_equal before_invoice, @invoice.reload.attributes
      assert_equal before_file, BillingB2cInvoiceWorkflow.read!(actor: @seller, order_id: @order_id)
      assert_kind_of String, BillingB2cCreditWorkflow.read!(actor: @seller, order_id: @order_id,
        invoice_id: @invoice.id, credit_id: first.id)
      assert_kind_of String, BillingB2cCreditWorkflow.read!(actor: @seller, order_id: @order_id,
        invoice_id: @invoice.id, credit_id: second.id)
      assert_raises(BillingB2cCreditWorkflow::Invalid) do
        BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
          request_key: SecureRandom.uuid, handover_event_id: second_event.id, lines: [ item ])
      end
    end
  end

  test "partial credits reject divergent replay and quantities beyond the declared event" do
    skip "Partial credit issuance is disabled pending SQL guard verification"
    scoped do
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      item_id = @handover.items.sole.fetch("order_item_id")
      event = BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
        original_event_id: withdrawal.id, reason: "goods_not_delivered",
        items: [ { order_item_id: item_id, quantity: "1" } ])
      key = SecureRandom.uuid
      assert_raises(BillingB2cCreditWorkflow::Invalid) do
        BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
          request_key: key, handover_event_id: event.id, lines: [ { order_item_id: item_id, quantity: "2" } ])
      end
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
      BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
        request_key: key, handover_event_id: event.id, lines: [ { order_item_id: item_id, quantity: "1" } ])
      assert_raises(BillingB2cCreditWorkflow::Invalid) do
        BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
          request_key: key, handover_event_id: event.id, lines: [ { order_item_id: item_id, quantity: "2" } ])
      end
    end
  end

  test "independent concurrent SQL credits cannot consume the same declared quantity twice" do
    skip "SQL guard verification is blocked"
    skip "Requires a pool with at least three connections" if ActiveRecord::Base.connection_pool.size < 3

    scoped do
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      item_id = @handover.items.sole.fetch("order_item_id")
      item = { order_item_id: item_id, quantity: "1" }
      event = BillingB2cHandover.amend!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
        original_event_id: withdrawal.id, reason: "goods_returned", items: [ item ])
      normalized = BillingB2cHandover.normalize_items!([ item ])
      fiscal = BillingB2cPartialCreditWorkflow.send(:calculate!, invoice_fiscal: @invoice.fiscal_snapshot,
        lines: normalized, fees: [])
      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do |index|
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            ActsAsTenant.with_tenant(@shop) do
              key = SecureRandom.uuid
              snapshot = { "format" => "b2c_test_partial_credit_v1", "test" => true, "not_valid" => true,
                "actor_id" => @seller.id, "request_key" => key, "source_order_id" => @order_id,
                "source_invoice_id" => @invoice.id, "source_invoice_number" => @invoice.number,
                "reason" => event.reason, "handover_trace_id" => event.id, "declared_at" => Time.current.iso8601(6) }
              BillingDocument.insert_all!([ { shop_id: @shop.id, billing_issuer_id: @invoice.billing_issuer_id,
                kind: "credit", original_invoice_id: @invoice.id, original_kind: "invoice",
                request_key: key, number: @invoice.number + 100 + index, amount_cents: fiscal.dig("totals", "total_cents"),
                issued_on: Date.current, snapshot:, fiscal_snapshot: fiscal,
                issuer_snapshot: @invoice.issuer_snapshot, legal_snapshot: @invoice.legal_snapshot,
                created_at: Time.current, updated_at: Time.current } ])
            end
            :inserted
          rescue ActiveRecord::StatementInvalid
            :rejected
          ensure
            Current.reset
            ActsAsTenant.current_tenant = nil
          end
        end
      end
      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { start << true }
      assert_equal %i[inserted rejected], Timeout.timeout(20) { threads.map(&:value) }.sort
      ActiveRecord::Base.connection.uncached do
        assert_equal 1, BillingDocument.where(original_invoice_id: @invoice.id).count
      end
    ensure
      threads&.each do |thread|
        thread.kill if thread.alive?
        thread.join
      end
    end
  end

  test "partial credit issuance is refused without database access" do
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql].to_s }
    error = ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_raises(BillingB2cCreditWorkflow::Invalid) do
        BillingB2cPartialCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
          request_key: SecureRandom.uuid, handover_event_id: @handover.id, lines: [])
      end
    end
    assert_equal :partial_credit_disabled, error.code
    assert_empty statements
    scoped { assert_empty BillingDocument.where(original_invoice_id: @invoice.id) }
  end

  test "SQL independently rejects invalid post invoice corrections and timestamps valid partial evidence" do
    scoped do
      withdrawal = BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id,
        request_key: SecureRandom.uuid, original_event_id: @handover.id)
      item_id = @handover.items.sole.fetch("order_item_id")
      attributes = { shop_id: @shop.id, order_id: @order_id, actor_id: @seller.id,
        request_key: SecureRandom.uuid, action: "amend", reason: "goods_not_delivered",
        original_event_id: withdrawal.id, occurred_at: 10.years.ago,
        items: [ { "order_item_id" => item_id, "quantity" => "1.0" } ] }
      assert_raises(ActiveRecord::StatementInvalid) do
        BillingB2cHandoverEvent.insert_all!([ attributes.merge(reason: "attestation_error") ])
      end
      assert_raises(ActiveRecord::StatementInvalid) do
        BillingB2cHandoverEvent.insert_all!([ attributes.merge(items: [ { "order_item_id" => item_id, "quantity" => "3" } ]) ])
      end
      id = BillingB2cHandoverEvent.insert_all!([ attributes ]).rows.sole.sole
      event = BillingB2cHandoverEvent.find(id)
      assert_operator event.occurred_at, :>, 1.minute.ago
      assert_equal "goods_not_delivered", event.reason
      assert_raises(BillingB2cCreditWorkflow::Invalid) { issue(reason: "goods_not_delivered") }
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    end
  end

  test "availability checks only guards and translations without tenant or business queries" do
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql].to_s }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_equal true, BillingB2cCreditWorkflow.available?
    end
    assert_empty statements.grep(/\bFROM\s+"?(?:orders|order_items|billing_documents|billing_document_files)\b/i)
    previous = ENV[BillingB2cCreditWorkflow::FLAG]
    ENV[BillingB2cCreditWorkflow::FLAG] = "0"
    statements.clear
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_equal false, BillingB2cCreditWorkflow.available?
    end
    assert_empty statements
  ensure
    ENV[BillingB2cCreditWorkflow::FLAG] = previous if previous
  end

  test "availability logs unexpected failures" do
    logger = Rails.logger
    original_error = logger.method(:error)
    original_check = BillingB2cCreditPdf.method(:translations_available?)
    messages = []
    logger.define_singleton_method(:error) { |message| messages << message }
    BillingB2cCreditPdf.define_singleton_method(:translations_available?) { raise "synthetic failure" }
    assert_equal false, BillingB2cCreditWorkflow.available?
    assert messages.any? { |message| message.include?("B2C credit availability check failed: RuntimeError") }
  ensure
    logger.define_singleton_method(:error, original_error) if original_error
    BillingB2cCreditPdf.define_singleton_method(:translations_available?, original_check) if original_check
  end

  test "only an explicit total goods reason and all fees are accepted" do
    scoped do
      [ { reason: "unpaid" }, { reason: "payment" }, { reason: "goods_returned", total_goods: false },
        { reason: "goods_returned", all_fees: false }, { reason: nil } ].each do |change|
        assert_raises(BillingB2cCreditWorkflow::Invalid) { issue(**change) }
      end
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    end
  end

  test "non delivery requires withdrawal of the active handover" do
    scoped do
      assert_raises(BillingB2cCreditWorkflow::Invalid) { issue(reason: "goods_not_delivered") }
      BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
        original_event_id: @handover.id)
      credit = issue(reason: "goods_not_delivered")
      assert_equal "goods_not_delivered", credit.snapshot.fetch("reason")
      assert_equal "invalidate", BillingB2cHandoverEvent.find(credit.snapshot.fetch("handover_trace_id")).action
      assert_equal credit.id, issue(reason: "goods_not_delivered", key: credit.request_key).id
    end
  end

  test "a seller may declare a total return after withdrawal without treating handover as external proof" do
    scoped do
      BillingB2cHandover.invalidate!(actor: @seller, order_id: @order_id, request_key: SecureRandom.uuid,
        original_event_id: @handover.id)
      Order.where(id: @order_id).update_all(status: "cancelled")
      credit = issue
      assert_equal "goods_returned", credit.snapshot.fetch("reason")
      assert_equal "invalidate", BillingB2cHandoverEvent.find(credit.snapshot.fetch("handover_trace_id")).action
    end
  end

  test "replay rejects changed declarations and a second key" do
    scoped do
      key = SecureRandom.uuid
      issue(key:)
      assert_raises(BillingB2cCreditWorkflow::Invalid) { issue(key:, reason: "goods_not_delivered") }
      assert_raises(BillingB2cCreditWorkflow::Invalid) { issue }
    end
  end

  test "read and issuance recheck selected tenant and seller identity" do
    scoped { issue }
    other = user(seller: true)
    application = SellerApplication.create!(user: other, status: "accepted")
    foreign_shop = Shop.create!(user: other, seller_application: application, name: "Other synthetic farm")
    foreign_session = other.sessions.create!(selected_shop_id: foreign_shop.id, shop_context_version: 1)
    ActsAsTenant.with_tenant(foreign_shop) do
      Current.set(session: foreign_session) do
        assert_raises(ActiveRecord::RecordNotFound, Pundit::NotAuthorizedError, BillingB2cCreditWorkflow::Invalid) do
          BillingB2cCreditWorkflow.read!(actor: other, order_id: @order_id, invoice_id: @invoice.id)
        end
      end
    end
    scoped do
      Current.set(session: foreign_session) do
        assert_raises(Pundit::NotAuthorizedError) { read_credit }
        assert_raises(Pundit::NotAuthorizedError) { issue }
      end
    end
  end

  test "a new owner reads the archive independently of its author and the anonymized order" do
    credit = scoped { issue }
    successor = user(seller: true)
    session = successor.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    scoped do
      Order.where(id: @order_id).update_all(status: "cancelled", anonymized_at: Time.current,
        user_id: nil, fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil,
        confirmed_fulfillment: nil, confirmed_fulfillment_at: nil)
    end
    Shop.where(id: @shop.id).update_all(user_id: successor.id)
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql].to_s }
    ActsAsTenant.with_tenant(@shop) do
      Current.set(session:) do
        bytes = nil
        ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
          bytes = BillingB2cCreditWorkflow.read!(actor: successor, order_id: @order_id, invoice_id: @invoice.id)
        end
        assert_equal BillingDocumentFile.find_by!(billing_document_id: credit.id).verified_bytes!, bytes
      end
    end
    assert_empty statements.grep(/\bFROM\s+"?(?:orders|order_items)\b/i)
    assert_empty statements.grep(/payment_status|order_payment_records/i)
    scoped { assert_raises(Pundit::NotAuthorizedError) { read_credit } }
  end

  test "delivery staff cannot create or read the seller's credit" do
    scoped do
      issue
      staff = user
      membership = ShopStaffMembership.create!(shop: @shop, user: staff, accepted_at: Time.current)
      membership.permissions.create!(shop: @shop, permission: "deliveries", granted_by: @seller,
        granted_at: Time.current)
      session = staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
      Current.set(session:, shop_access: nil) do
        assert_raises(BillingB2cCreditWorkflow::Invalid, Pundit::NotAuthorizedError) do
          BillingB2cCreditWorkflow.read!(actor: staff, order_id: @order_id, invoice_id: @invoice.id)
        end
        assert_raises(BillingB2cCreditWorkflow::Invalid, Pundit::NotAuthorizedError) do
          BillingB2cCreditWorkflow.issue!(actor: staff, order_id: @order_id, invoice_id: @invoice.id,
            request_key: SecureRandom.uuid, reason: "goods_returned", total_goods: true, all_fees: true)
        end
      end
    end
  end

  test "effective SQL guards refuse changes to the archived credit and file" do
    scoped do
      credit = issue
      file = BillingDocumentFile.find_by!(billing_document_id: credit.id)
      connection = ActiveRecord::Base.connection
      [
        "UPDATE public.billing_documents SET number = number WHERE id = #{Integer(credit.id)}",
        "DELETE FROM public.billing_document_files WHERE id = #{Integer(file.id)}"
      ].each do |sql|
        error = assert_raises(ActiveRecord::StatementInvalid) do
          ApplicationRecord.transaction(requires_new: true) { connection.execute(sql) }
        end
        assert_includes %w[42501 55000], error.cause.result.error_field(PG::Result::PG_DIAG_SQLSTATE)
      end
      assert_equal credit.id, BillingDocument.find(credit.id).id
      assert_equal file.sha256, BillingDocumentFile.find(file.id).sha256
    end
  end

  test "an inconclusive SQL protection probe prevents issuance" do
    scoped do
      connection = ActiveRecord::Base.connection
      original = connection.method(:select_value)
      connection.define_singleton_method(:select_value) do |sql, *args, **kwargs|
        sql.include?("has_parameter_privilege") ? false : original.call(sql, *args, **kwargs)
      end
      assert_raises(BillingB2cCreditWorkflow::Unavailable) { issue }
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    ensure
      connection.define_singleton_method(:select_value, original) if original
    end
  end

  test "every page of a long credit carries the test marker" do
    scoped do
      fiscal = @invoice.fiscal_snapshot.deep_dup
      fiscal["lines"] = Array.new(80) { fiscal.fetch("lines").first.deep_dup }
      document = BillingDocument.new(kind: "credit", number: 123)
      bytes = BillingB2cCreditPdf.render(document:, invoice: @invoice, fiscal:, reason: "goods_returned")
      pages = PDF::Reader.new(StringIO.new(BillingB2cCreditPdf.verify!(bytes))).pages
      assert_operator pages.size, :>, 1
      assert pages.all? { |page| page.text.include?(I18n.t("invoicing.b2c_test_credit.marker", locale: :fr)) }
    end
  end

  test "PDF text validation preserves UTF-8 and US-ASCII text and rejects invalid encoding" do
    pdf = Prawn::Document.new
    pdf.font(Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s)
    [ "Résumé", "2.0".encode(Encoding::US_ASCII) ].each do |text|
      assert_same text, BillingB2cCreditPdf.send(:safe_text!, text, pdf:)
    end
    invalid = "\xFF".dup.force_encoding(Encoding::UTF_8)
    assert_raises(BillingDocumentFileArchive::InvalidFile) do
      BillingB2cCreditPdf.send(:safe_text!, invalid, pdf:)
    end
  end

  test "PDF failure rolls back document and issuer number" do
    original = BillingB2cCreditPdf.method(:render)
    BillingB2cCreditPdf.define_singleton_method(:render) { |**| raise BillingDocumentFileArchive::InvalidFile }
    scoped do
      before = @issuer.reload.next_number
      assert_raises(BillingDocumentFileArchive::InvalidFile) { issue }
      assert_equal before, @issuer.reload.next_number
      assert_empty BillingDocument.where(original_invoice_id: @invoice.id)
    end
  ensure
    BillingB2cCreditPdf.define_singleton_method(:render, original) if original
  end

  test "two calls with different keys serialize to a single credit" do
    start = Queue.new
    ready = Queue.new
    threads = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          scoped do
            ready << true
            start.pop
            begin
              issue
            rescue BillingB2cCreditWorkflow::Invalid => error
              error
            end
          end
        end
      ensure
        Current.reset
        ActsAsTenant.current_tenant = nil
      end
    end
    2.times { Timeout.timeout(10) { ready.pop } }
    2.times { start << true }
    results = threads.map { |thread| Timeout.timeout(20) { thread.value } }
    assert_equal 1, results.count { |value| value.is_a?(BillingDocument) }
    assert_equal 1, results.count { |value| value.is_a?(BillingB2cCreditWorkflow::Invalid) }
    scoped { assert_equal 1, BillingDocument.where(original_invoice_id: @invoice.id).count }
  ensure
    threads&.each { |thread| thread.kill if thread.alive? }
    threads&.each(&:join)
  end

  test "historical file kinds are rejected rather than read as synthetic originals" do
    scoped do
      credit = issue
      file = BillingDocumentFile.find_by!(billing_document_id: credit.id)
      historical = BillingDocumentFile.new(shop_id: file.shop_id, billing_document_id: credit.id,
        kind: "original_pdf", media_type: file.media_type, content: file.content,
        byte_size: file.byte_size, sha256: file.sha256)
      assert_raises(BillingDocumentFileArchive::InvalidFile) do
        BillingB2cCreditWorkflow.send(:verify_file!, document: credit, file: historical)
      end
    end
  end

  test "disabled opt in refuses before inspecting arguments or executing SQL" do
    previous = ENV[BillingB2cCreditWorkflow::FLAG]
    ENV[BillingB2cCreditWorkflow::FLAG] = "0"
    statements = []
    subscriber = ->(_name, _start, _finish, _id, payload) { statements << payload[:sql] }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      assert_raises(BillingB2cCreditWorkflow::Unavailable) do
        BillingB2cCreditWorkflow.read!(actor: nil, order_id: nil, invoice_id: nil)
      end
    end
    assert_empty statements
  ensure
    ENV[BillingB2cCreditWorkflow::FLAG] = previous
  end

  private
    def user(seller: false)
      User.create!(email_address: "credit-#{SecureRandom.uuid}@example.test",
        password: "synthetic-password", email_verified_at: Time.current, seller:)
    end

    def scoped(&block)
      ActsAsTenant.with_tenant(@shop) { Current.set(session: @session, shop_access: nil, &block) }
    end

    def issue(key: SecureRandom.uuid, reason: "goods_returned", total_goods: true, all_fees: true)
      BillingB2cCreditWorkflow.issue!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id,
        request_key: key, reason:, total_goods:, all_fees:)
    end

    def read_credit
      BillingB2cCreditWorkflow.read!(actor: @seller, order_id: @order_id, invoice_id: @invoice.id)
    end

    def create_invoice!
      order = Order.select(:id, :shop_id, :status, :professional_customer_id, :subtotal_cents, :fee_cents,
        :total_cents, :fee_price_basis).find(@order_id)
      items = OrderItem.where(shop_id: @shop.id, order_id: @order_id).order(:id).to_a
      order.association(:order_items).target = items
      order.association(:order_items).loaded!
      fiscal = BillingB2cFiscalCalculation.invoice!(order:)
      confirmation = BillingB2cOrderConfirmation.find_by!(shop_id: @shop.id, order_id: @order_id)
      context = confirmation.snapshot.fetch("b2c_document_context")
      fulfillment = { "mode" => "pickup", "delivery_destination" => "not_applicable" }
      key = SecureRandom.uuid
      snapshot = BillingB2cInvoiceWorkflow.send(:document_snapshot, actor: @seller, order:, confirmation:,
        context:, fulfillment:, handover: @handover, request_key: key, shop_name: @shop.name,
        pickup_invoice_requested: true, declared_at: Time.current.iso8601(6))
      ApplicationRecord.transaction do
        number = BillingWorkflow.send(:take_number!, @issuer.id)
        document = BillingDocument.create!(shop_id: @shop.id, billing_issuer_id: @issuer.id, kind: "invoice",
          b2c_order_id: @order_id, b2c_handover_event_id: @handover.id, request_key: key, number:,
          amount_cents: fiscal.dig("totals", "total_cents"), issued_on: Time.current.in_time_zone("Paris").to_date,
          snapshot:, fiscal_snapshot: fiscal,
          issuer_snapshot: { "legal_reference" => @issuer.legal_reference, "legal_identity" => @issuer.legal_identity },
          legal_snapshot: BillingB2cInvoiceWorkflow.send(:legal_snapshot))
        BillingDocumentFileArchive.send(:persist!, document:, kind: "synthetic_original_pdf", producer: ->(_) {
          pdf = Prawn::Document.new
          pdf.font(Rails.root.join("vendor/fonts/DejaVuSans.ttf").to_s)
          pdf.text TRANSLATIONS.dig(:invoicing, :b2c_test_invoice, :marker)
          pdf.render.b
        })
        document
      end
    end

    def create_source!
      point = FulfillmentPoint.create!(shop: @shop, name: "Synthetic pickup", mode: "pickup", location: "Synthetic")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      product = Product.create!(shop: @shop, name: "Synthetic item", unit_code: "piece",
        minimum_quantity: 1, quantity_step: 1, published: true,
        tax_rate_percent: BigDecimal("20"), tax_treatment: "taxable")
      fiscal = ProductPricing.fiscal_snapshot(price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100,
        discount_unit_ht_cents: nil, discount_percent: nil, tax_rate_percent: BigDecimal("20"),
        tax_treatment: "taxable", tax_legal_reference: nil)
      rule = { "fiscal" => fiscal }
      item = { "product_id" => product.id, "name" => product.name, "quantity" => "2.0",
        "unit_code" => "piece", "minimum_quantity" => "1.0", "quantity_step" => "1.0",
        "unit_price_cents" => 120, "line_total_cents" => 240, "price_basis" => "ttc",
        "tax_rate_percent" => "20.0", "tax_treatment" => "taxable", "tax_legal_reference" => nil,
        "price_rule" => rule }
      point_snapshot = { "mode" => "pickup", "name" => point.name, "location" => point.location }
      slot_snapshot = { "starts_at" => slot.starts_at.iso8601, "ends_at" => slot.ends_at.iso8601 }
      context = { "customer_kind" => "consumer", "sale_country" => "france", "invoice_request" => "requested",
        "delivery_destination" => "not_applicable" }
      summary = { "items" => [ item ], "subtotal_cents" => 240, "fee_cents" => 120, "total_cents" => 360,
        "fee_price_basis" => "ttc", "b2c_document_context" => context, "point" => point_snapshot,
        "slot_id" => slot.id, "slot" => slot_snapshot }
      fulfillment = summary.slice("point", "slot_id", "slot")
      id = Order.insert_all!([ { shop_id: @shop.id, user_id: @buyer.id, fulfillment_slot_id: slot.id,
        submission_key: SecureRandom.uuid, summary_digest: "synthetic", summary:, status: "ready",
        subtotal_cents: 240, fee_cents: 120, total_cents: 360, fee_price_basis: "ttc",
        confirmed_fulfillment: fulfillment, confirmed_fulfillment_at: Time.current } ]).rows.sole.sole
      OrderItem.insert_all!([ { shop_id: @shop.id, order_id: id, product_id: product.id,
        product_name: product.name, quantity: 2, unit_code: "piece", minimum_quantity: 1, quantity_step: 1,
        unit_price_cents: 120, line_total_cents: 240, price_rule: rule,
        price_basis: "ttc", tax_rate_percent: 20, tax_treatment: "taxable" } ])
      order = Order.select(:id, :shop_id, :user_id, :summary).find(id)
      ApplicationRecord.transaction do
        BillingB2cOrderConfirmationWorkflow.capture!(order:, actor: @buyer, summary:)
      end
      source_item = OrderItem.select(:id, :quantity).find_by!(order_id: id)
      handover = BillingB2cHandover.record!(actor: @seller, order_id: id, request_key: SecureRandom.uuid,
        items: [ { order_item_id: source_item.id, quantity: source_item.quantity.to_s("F") } ])
      [ id, handover ]
    end
end

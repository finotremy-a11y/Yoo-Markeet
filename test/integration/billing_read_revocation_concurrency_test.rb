require "test_helper"
require "timeout"
require "pdf/reader"
require_relative "../test_helpers/professional_scenario_helper"
require_relative "../test_helpers/billing_legal_test_helper"

class BillingReadRevocationConcurrencyTest < ActionDispatch::IntegrationTest
  include ProfessionalScenarioHelper
  include BillingLegalTestHelper
  self.fixture_table_names = []
  self.use_transactional_tests = false

  def users(name)
    { one: @seed_seller, two: @seed_buyer }.fetch(name)
  end

  setup do
    skip "Requires a disposable isolated test database" unless ENV["BILLING_ISOLATED_TEST"] == "1"

    @previous_billing_flag = Rails.configuration.x.billing_enabled
    Rails.configuration.x.billing_enabled = true
    @seed_seller = User.create!(email_address: "owner-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    @seed_buyer = User.create!(email_address: "buyer-#{SecureRandom.hex(6)}@example.test",
      password: "password", email_verified_at: Time.current)
    build_professional_scenario
    ActsAsTenant.with_tenant(@shop) do
      @access.update!(can_view_invoice_drafts: true, can_view_deliveries: true)
      @product_name = "Synthetic-#{SecureRandom.hex(12)}"
      @product.update!(name: @product_name, tax_rate_percent: 20, tax_treatment: "taxable")
      @product.price_rules.find_by!(customer_type: "professional").update!(superseded_at: Time.current)
      @product.price_rules.create!(shop: @shop, created_by: @seller, customer_type: "professional",
        price_cents: 120, price_basis: "ttc", gross_unit_ht_cents: 100)
      @slot.fulfillment_point.update!(fee_cents: 0)
      order = submit_professional_order
      deliver_professional_order(order)
      @note = order.reload.delivery_note
      Current.session = @seller_session
      issuer = BillingIssuer.create!(shop: @shop, legal_reference: SecureRandom.uuid, legal_identity: { "name" => "Synthetic issuer" })
      BillingIssuerShop.create!(shop: @shop, billing_issuer: issuer)
      draft = InvoiceDraftWorkflow.prepare!(actor: @seller, customer_id: @customer.id,
        month: @note.delivered_at.in_time_zone("Paris").strftime("%Y-%m"), note_ids: [ @note.id ], key: SecureRandom.uuid)
      version = InvoiceDraftWorkflow.generate!(actor: @seller, draft_id: draft.id, key: SecureRandom.uuid)
      details = synthetic_billing_details(customer: @customer, notes: [ @note ])
      invoice = BillingWorkflow.issue!(actor: @seller, draft_id: draft.id, version_id: version.id, request_key: SecureRandom.uuid,
        legal_details: details)
      line = invoice.billing_invoice_lines.first
      @credit = BillingWorkflow.credit!(actor: @seller, invoice_id: invoice.id,
        lines: [ { original_line_id: line.id, quantity: "1" } ], expected: { base_cents: 100, tax_cents: 20, total_cents: 120 },
        request_key: SecureRandom.uuid, identity_confirmation: details.slice(:issuer, :customer),
        credit_intention: "original_invoice")
    end
    Current.reset
    @reader = browser_for(@buyer)
    @seller_browser = browser_for(@seller)
    @seller_browser.get seller_professional_customer_path(@customer)
    assert_equal 200, @seller_browser.response.status
  end

  teardown do
    Rails.configuration.x.billing_enabled = @previous_billing_flag unless @previous_billing_flag.nil?
    Current.reset
  end

  %i[credit_html note_html note_pdf].each do |document|
    test "#{document} denies access when revocation commits first" do
      locked = Queue.new
      release = Queue.new
      revoked = Queue.new
      started = Queue.new
      result = Queue.new
      workers = []
      workers << worker do |connection|
        ApplicationRecord.transaction do
          revoke_access
          raise "revocation failed" unless @seller_browser.response.status == 302
          locked << connection.select_value("SELECT pg_backend_pid()").to_i
          Timeout.timeout(10) { release.pop }
        end
        revoked << true
      rescue StandardError => error
        revoked << error
      end
      begin
        revoker_pid = pop(locked)
        workers << worker do |connection|
          started << connection.select_value("SELECT pg_backend_pid()").to_i
          @reader.get document_path(document)
          result << [ @reader.response.status, @reader.response.body ]
        rescue StandardError => error
          result << error
        end
        assert_blocked(pop(started), revoker_pid, /"shops".*FOR SHARE/im)
        assert_raises(ThreadError) { result.pop(true) }
        release << true
        assert_equal true, pop(revoked)
        status, body = pop(result)
        assert_equal 404, status
        assert_not_includes body, @product_name
      ensure
        release << true
        finish_workers(workers)
      end
    end

    test "#{document} finishes before a concurrent revocation" do
      checked = Queue.new
      release = Queue.new
      result = Queue.new
      started = Queue.new
      revoked = Queue.new
      workers = []
      workers << worker do |connection|
        pid = connection.select_value("SELECT pg_backend_pid()").to_i
        subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
          sql = payload[:sql].to_s
          next unless Thread.current[:observe_document] &&
            sql.match?(/FROM "professional_customer_accesses".*FOR UPDATE/im)

          Thread.current[:observe_document] = false
          checked << pid
          Timeout.timeout(10) { release.pop }
        end
        begin
          Thread.current[:observe_document] = true
          @reader.get document_path(document)
          text = if document == :note_pdf && @reader.response.status == 200
            PDF::Reader.new(StringIO.new(@reader.response.body)).pages.map(&:text).join("\n")
          else
            @reader.response.body
          end
          result << [ @reader.response.status, text ]
        rescue StandardError => error
          result << error
        ensure
          ActiveSupport::Notifications.unsubscribe(subscriber)
        end
      end
      begin
        reader_pid = pop(checked)
        workers << worker do |connection|
          started << connection.select_value("SELECT pg_backend_pid()").to_i
          revoke_access
          revoked << @seller_browser.response.status
        rescue StandardError => error
          revoked << error
        end
        assert_blocked(pop(started), reader_pid, /"shops".*FOR UPDATE/im)
        assert_raises(ThreadError) { revoked.pop(true) }
        release << true
        status, text = pop(result)
        assert_equal 200, status
        assert_includes text, @product_name
        assert_equal 302, pop(revoked)
        @reader.get document_path(document)
        assert_equal 404, @reader.response.status
        assert_not_includes @reader.response.body, @product_name
      ensure
        release << true
        finish_workers(workers)
      end
    end
  end

  private
    def document_path(document)
      case document
      when :credit_html then billing_credit_path(@credit)
      when :note_html then delivery_note_path(@note)
      when :note_pdf then delivery_note_path(@note, format: :pdf)
      else raise ArgumentError, "Unknown synthetic document"
      end
    end

    def browser_for(user)
      browser = ActionDispatch::Integration::Session.new(Rails.application)
      cookie = ActionDispatch::TestRequest.create.cookie_jar
      cookie.signed[:session_id] = user.sessions.create!.id
      browser.cookies["session_id"] = cookie[:session_id]
      browser
    end

    def revoke_access
      @seller_browser.patch seller_professional_customer_professional_customer_access_path(@customer, @access)
    end

    def worker(&block)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          connection.execute("SET statement_timeout = '8s'")
          block.call(connection)
        ensure
          Current.reset
          connection.execute("RESET statement_timeout")
        end
      end
    end

    def pop(queue)
      result = Timeout.timeout(10) { queue.pop }
      raise result if result.is_a?(StandardError)

      result
    end

    def assert_blocked(waiter, blocker, query)
      row = Timeout.timeout(10) do
        loop do
          data = ActiveRecord::Base.connection.uncached do
            ActiveRecord::Base.connection.select_one(<<~SQL)
              SELECT wait_event_type, query, #{Integer(blocker)} = ANY(pg_blocking_pids(pid)) AS blocked
              FROM pg_stat_activity WHERE pid = #{Integer(waiter)}
            SQL
          end
          break data if data && data["blocked"]
          Thread.pass
        end
      end
      assert_equal "Lock", row.fetch("wait_event_type")
      assert_match query, row.fetch("query")
    end

    def finish_workers(workers)
      workers.each do |thread|
        next if thread.join(12)

        thread.kill
        thread.join
        flunk "concurrency worker timed out"
      end
    end
end

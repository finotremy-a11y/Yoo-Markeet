require "test_helper"
require "csv"
require "pdf/reader"
require "timeout"

class SellerExportAsyncWorkflowTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  parallelize(workers: 1)

  setup do
    @settings = %i[seller_export_async_admission_enabled seller_export_async_worker_enabled
      seller_order_export_enabled seller_professional_customer_export_enabled]
      .to_h { |key| [ key, Rails.configuration.x.public_send(key) ] }
    @settings.each_key { |key| Rails.configuration.x.public_send("#{key}=", true) }
    @owner = User.create!(email_address: "async-export-#{SecureRandom.hex(12)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Boutique synthétique")
    @session = @owner.sessions.create!
    Current.session = @session
    ShopSelection.bootstrap!(user: @owner, session: @session)
    @session = Current.session
    @buyer = User.create!(email_address: "async-buyer-#{SecureRandom.hex(12)}@example.com",
      password: "password", email_verified_at: Time.current)
    ActsAsTenant.with_tenant(@shop) do
      @point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Adresse fictive")
      @slot = @point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @order = Order.create!(user: @buyer, fulfillment_slot: @slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "private" => "confidentiel" }, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      @customer = ProfessionalCustomer.create!(name: "Épicerie été;\"citée\"\nSuite", reference: "=000123",
        commercial_terms: "SECRET TERMS", instructions: "SECRET INSTRUCTIONS")
    end
    @original_render = SellerExportAsyncWorkflow.method(:render)
    @original_adapter = SellerExportRenderJob.queue_adapter
    @jobs = []
    @extras = []
  end

  teardown do
    SellerExportAsyncWorkflow.define_singleton_method(:render, @original_render) if @original_render
    SellerExportAsyncWorkflow.singleton_class.send(:private, :render)
    SellerExportRenderJob.queue_adapter = @original_adapter if @original_adapter
    SolidQueue::Job.where(id: @jobs).delete_all if @jobs&.any?
    shops = [ @shop, *@extras.to_a.map { it[:shop] } ].compact
    shops.each do |shop|
      ActsAsTenant.with_tenant(shop) do
        claims = SellerExportRenderClaim.where(shop_id: shop.id)
        blobs = ActiveStorage::Blob.where(id: claims.pluck(:blob_id).compact).to_a
        [ SellerOrderExport, SellerProfessionalCustomerExport ].each do |model|
          ids = model.where(shop_id: shop.id).pluck(:id)
          ActiveStorage::Attachment.where(record_type: model.name, record_id: ids).delete_all
          model.where(id: ids).delete_all
        end
        blobs.each { it.service.delete(it.key); it.delete }
        SellerOrderExportEvent.where(shop_id: shop.id).delete_all
        SellerProfessionalCustomerExportEvent.where(shop_id: shop.id).delete_all
        claims.delete_all
        SellerExportOutbox.where(shop_id: shop.id).delete_all
        SellerExportRenderAdmission.where(shop_id: shop.id).delete_all
        ProfessionalCustomerEvent.where(shop_id: shop.id).delete_all
        ProfessionalCustomer.where(shop_id: shop.id).delete_all
        OrderEvent.where(shop_id: shop.id).delete_all
        Order.where(shop_id: shop.id).delete_all
        FulfillmentSlot.where(shop_id: shop.id).delete_all
        FulfillmentPoint.where(shop_id: shop.id).delete_all
      end
    end
    if @membership
      ActsAsTenant.with_tenant(@shop) do
        ShopStaffPermission.where(shop_staff_membership_id: @membership.id).delete_all
        @membership.delete
      end
    end
    users = [ @owner, @buyer, *@extras.to_a.map { it[:actor] } ].compact
    Session.where(user_id: users.map(&:id)).delete_all
    shops.each(&:delete)
    [ @application, *@extras.to_a.map { it[:application] } ].compact.each(&:delete)
    users.each(&:delete)
    @settings&.each { |key, value| Rails.configuration.x.public_send("#{key}=", value) }
    Current.reset
  end

  %w[orders professional_customers].product(%w[csv pdf]).each do |domain, format|
    test "#{domain} #{format} preserves every authorized field and expires at publication not admission" do
      admission = request(domain: domain, format: format)
      assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerExportOutbox.count }
      assert_nil Current.shop_context_snapshot
      observed = nil
      hook_render do |current, snapshot|
        assert_not ApplicationRecord.connection.transaction_open?
        assert_equal admission.id, current.id
        observed = snapshot
      end
      export = nil
      travel 2.hours do
        assert_equal :published, execute(admission)
        export = exported(domain)
        assert_equal observed[:at], export.snapshot_at
        assert_equal export.ready_at + 24.hours, export.expires_at
        assert_operator export.ready_at, :>, admission.created_at + 1.hour
        rows = domain == "orders" ? [
          @order.id.to_s, @order.created_at.in_time_zone("Europe/Paris").iso8601, I18n.t("orders.statuses.#{@order.status}")
        ] : [ @customer.id.to_s, @customer.name, @customer.reference,
          @customer.created_at.in_time_zone("Europe/Paris").iso8601 ]
        assert_equal [ rows ], observed[:rows]
        data = download(domain, export)
        if format == "csv"
          expected = rows.dup
          expected[1] = "'#{expected[1]}" if domain == "professional_customers"
          expected[2] = "'#{expected[2]}" if domain == "professional_customers"
          assert_equal [ observed[:columns], expected ], CSV.parse(data, col_sep: ";")
        else
          text = PDF::Reader.new(StringIO.new(data)).pages.map(&:text).join("\n")
          rows.each { |value| value.to_s.split("\n").each { assert_includes text, it } }
          assert_includes text, observed[:at].in_time_zone("Europe/Paris").iso8601
          assert_not_includes text, "'=000123"
          %w[SECRET confidentiel].each { assert_not_includes text, it }
        end
        %w[SECRET confidentiel].each { assert_not_includes data, it }
        assert_equal :duplicate, execute(admission)
      end
      travel_to(export.expires_at) do
        assert_raises(domain == "orders" ? SellerOrderExportWorkflow::Invalid : SellerProfessionalCustomerExportWorkflow::Invalid) {
          download(domain, export)
        }
      end
    end
  end

  test "outbox failure rolls back admission and slot occupancy" do
    original = SellerExportOutbox.method(:create!)
    SellerExportOutbox.define_singleton_method(:create!) { |**| raise IOError }
    assert_raises(IOError) { request }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerExportRenderAdmission.count }
  ensure
    SellerExportOutbox.define_singleton_method(:create!, original)
  end

  test "outbox and claim cannot reference an admission from another tenant" do
    admission = request
    other = extra_shop
    now = Time.current
    attributes = { shop_id: other[:shop].id, seller_export_render_admission_id: admission.id,
      created_at: now, updated_at: now }
    ActsAsTenant.without_tenant do
      assert_raises(ActiveRecord::InvalidForeignKey) {
        SellerExportOutbox.where(seller_export_render_admission_id: admission.id).update_all(shop_id: other[:shop].id)
      }
      assert_raises(ActiveRecord::InvalidForeignKey) {
        SellerExportRenderClaim.insert_all!([ attributes.merge(owner_token: SecureRandom.uuid, fencing_token: admission.fencing_token) ])
      }
    end
    ActsAsTenant.with_tenant(other[:shop]) do
      assert_equal 0, SellerExportOutbox.count
      assert_equal 0, SellerExportRenderClaim.count
    end
  end

  test "certain journal failure retains its private blob but atomically records failure and releases without retry" do
    admission = request
    original = SellerOrderExportEvent.method(:create!)
    SellerOrderExportEvent.define_singleton_method(:create!) { |**| raise IOError, "SECRET JOURNAL CONTENT" }
    error = assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_nil error.cause
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 0, SellerOrderExport.count
      assert_equal 0, SellerOrderExportEvent.count
      claim = SellerExportRenderClaim.sole
      assert claim.failed_at
      assert claim.blob.service.exist?(claim.staged_blob_key)
      assert_nil claim.published_at
      assert_equal :duplicate, execute(admission)
      assert_failure_released(admission)
      assert_not_equal admission.id, request.id
    end
  ensure
    SellerOrderExportEvent.define_singleton_method(:create!, original)
  end

  test "stale fencing after rendering forbids publication and does not reopen the slot" do
    admission = request
    hook_render do
      ActsAsTenant.with_tenant(@shop) do
        SellerExportRenderAdmission.where(id: admission.id).update_all(fencing_token: SecureRandom.uuid)
      end
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request }
  end

  test "obsolete envelope cannot claim and a changed worker owner token fences publication" do
    admission = request
    assert_equal :obsolete, SellerExportAsyncWorkflow.run!(admission_id: admission.id, fencing_token: SecureRandom.uuid)
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerExportRenderClaim.count }
    hook_render do
      ActsAsTenant.with_tenant(@shop) do
        SellerExportRenderClaim.where(seller_export_render_admission_id: admission.id).update_all(owner_token: SecureRandom.uuid)
      end
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 0, SellerOrderExport.count
      assert_nil admission.reload.released_at
    end
  end

  test "A B A switch without request snapshot blocks publication" do
    admission = request
    hook_render do
      @session.update_columns(selected_shop_id: nil, shop_context_version: @session.shop_context_version + 1)
      @session.update_columns(selected_shop_id: @shop.id, shop_context_version: @session.shop_context_version + 1)
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
  end

  test "professional source edit blocks whole publication" do
    admission = request(domain: "professional_customers")
    hook_render { ActsAsTenant.with_tenant(@shop) { @customer.update!(reference: "changed") } }
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerProfessionalCustomerExport.count }
  end

  test "order anonymization between capture and publication rejects entire artifact" do
    admission = request
    hook_render do
      ActsAsTenant.with_tenant(@shop) do
        @order.update_columns(user_id: nil, fulfillment_slot_id: nil, submission_key: nil, summary_digest: nil,
          anonymized_at: Time.current)
      end
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
  end

  test "guard withdrawal during rendering blocks publication and no automatic render retry occurs" do
    admission = request
    calls = 0
    hook_render do
      calls += 1
      Rails.configuration.x.seller_export_async_worker_enabled = false
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    Rails.configuration.x.seller_export_async_worker_enabled = true
    assert_equal :duplicate, execute(admission)
    assert_equal 1, calls
  end

  test "missing private file refuses download after successful publication" do
    admission = request
    assert_equal :published, execute(admission)
    export = exported("orders")
    export.file.blob.service.delete(export.file.blob.key)
    assert_raises(SellerOrderExportWorkflow::Invalid) { download("orders", export) }
  end

  test "successful publication releases its slot and a new admission captures fresh sources without replaying old claim" do
    first = request(domain: "professional_customers")
    assert_equal :published, execute(first)
    ActsAsTenant.with_tenant(@shop) do
      first.reload
      assert first.released_at
      assert_nil first.seller_export_render_slot_id
      @customer.update!(reference: "000456")
    end
    second = request(domain: "professional_customers")
    assert_not_equal first.fencing_token, second.fencing_token
    assert_equal :published, execute(second)
    assert_equal :duplicate, execute(first)
    ActsAsTenant.with_tenant(@shop) do
      exports = SellerProfessionalCustomerExport.order(:id).to_a
      assert_equal 2, exports.size
      assert_raises(SellerProfessionalCustomerExportWorkflow::Invalid) { download("professional_customers", exports.first) }
      assert_equal "'000456", CSV.parse(download("professional_customers", exports.last), col_sep: ";").last[2]
    end
  end

  test "session termination during render blocks publication and releases only after render returns" do
    admission = request
    hook_render { @session.destroy! }
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 0, SellerOrderExport.count
      assert_failure_released(admission)
      assert_equal @session.id, admission.captured_session_id
    end
  end

  test "staff withdrawal then regrant during render cannot restore publication" do
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(user: @buyer, accepted_at: Time.current)
      %w[orders exports].each {
        @membership.permissions.create!(permission: it, granted_by: @owner, granted_at: Time.current)
      }
    end
    @session = @buyer.sessions.create!
    Current.session = @session
    ShopSelection.bootstrap!(user: @buyer, session: @session)
    @session = Current.session
    admission = request(actor: @buyer)
    hook_render do
      ActsAsTenant.with_tenant(@shop) do
        @membership.permissions.find_by!(permission: "orders").destroy!
        @membership.permissions.create!(permission: "orders", granted_by: @owner, granted_at: Time.current)
      end
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
    assert_failure_released(admission)
  end

  test "partial upload is tracked without publication or a second upload on duplicate delivery" do
    admission = request
    service = ActiveStorage::Blob.service
    original = service.method(:upload)
    calls = 0
    service.define_singleton_method(:upload) do |*args, **kwargs|
      calls += 1
      original.call(*args, **kwargs)
      raise IOError, "Synthetic upload acknowledgement failure"
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_equal :duplicate, execute(admission)
    assert_equal 1, calls
    ActsAsTenant.with_tenant(@shop) do
      claim = SellerExportRenderClaim.sole
      assert claim.failed_at
      assert claim.blob.service.exist?(claim.staged_blob_key)
      assert_equal 0, SellerOrderExport.count
      assert_equal 0, SellerOrderExportEvent.count
      assert_nil admission.reload.released_at
    end
  ensure
    service.define_singleton_method(:upload, original) if original
  end

  test "public storage configuration refuses staging and safely releases the completed renderer" do
    admission = request
    service = ActiveStorage::Blob.service
    original = service.method(:public?)
    service.define_singleton_method(:public?) { true }
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    ActsAsTenant.with_tenant(@shop) do
      assert_nil SellerExportRenderClaim.sole.blob_id
      assert_equal 0, SellerOrderExport.count
      assert_failure_released(admission)
    end
  ensure
    service.define_singleton_method(:public?, original) if original
  end

  test "logout before capture records failure and releases without ever starting render" do
      admission = request
      @session.destroy!
      hook_render { flunk "logged out capture must never render" }
      assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
      assert_failure_released(admission)
      assert_equal :duplicate, execute(admission)
      assert_nil ActsAsTenant.with_tenant(@shop) { SellerExportRenderClaim.sole.captured_at }
    end

  test "unsupported glyph releases after the synchronous PDF renderer raises without a second render" do
      ActsAsTenant.with_tenant(@shop) { @customer.update!(name: "Épicerie \u{1F9EC}") }
      admission = request(domain: "professional_customers", format: "pdf")
      calls = 0
      hook_render { calls += 1 }
      assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
      assert_failure_released(admission)
      assert_equal :duplicate, execute(admission)
      assert_equal 1, calls
      ActsAsTenant.with_tenant(@shop) do
        assert_equal "PrivateExportPdf::UnsupportedCharacter", SellerExportRenderClaim.sole.failure_class
        assert_nil SellerExportRenderClaim.sole.blob_id
        assert_equal 0, SellerProfessionalCustomerExport.count
      end
    end

  test "failure transaction rolls back its failure marker and slot release together" do
      admission = request
      @session.destroy!
      original = SellerExportAsyncWorkflow.method(:release!)
      SellerExportAsyncWorkflow.define_singleton_method(:release!) do |*args|
        original.call(*args)
        raise IOError, "Synthetic failure after slot update"
      end
      assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
      ActsAsTenant.with_tenant(@shop) do
        assert_nil SellerExportRenderClaim.sole.failed_at
        assert_nil admission.reload.released_at
        assert admission.seller_export_render_slot_id
      end
      assert_equal :duplicate, execute(admission)
    ensure
      SellerExportAsyncWorkflow.define_singleton_method(:release!, original) if original
      SellerExportAsyncWorkflow.singleton_class.send(:private, :release!)
    end

  test "finalization failure logs only its class without releasing or exposing exception details" do
    admission = request
    @session.destroy!
    output = StringIO.new
    original_logger = Rails.logger
    original = SellerExportAsyncWorkflow.method(:finalize_failure!)
    Rails.logger = ActiveSupport::Logger.new(output)
    SellerExportAsyncWorkflow.define_singleton_method(:finalize_failure!) do |*, **|
      raise IOError, "SECRET FINALIZATION CONTENT", cause: ArgumentError.new("SECRET CAUSE CONTENT")
    end
    error = assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    assert_nil error.cause
    assert_includes output.string, "seller_export_async.finalization_failed error=IOError"
    assert_includes output.string, "seller_export_async.blocked error=SellerExportAsyncWorkflow::Unavailable"
    assert_equal [
      "seller_export_async.finalization_failed error=IOError",
      "seller_export_async.blocked error=SellerExportAsyncWorkflow::Unavailable"
    ], output.string.lines.map(&:chomp)
    [ "SECRET", "ArgumentError", admission.fencing_token, @owner.email_address ].each do |value|
      assert_not_includes output.string, value
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_nil SellerExportRenderClaim.sole.failed_at
      assert_nil admission.reload.released_at
      assert admission.seller_export_render_slot_id
    end
    assert_equal :duplicate, execute(admission)
  ensure
    Rails.logger = original_logger if original_logger
    SellerExportAsyncWorkflow.define_singleton_method(:finalize_failure!, original) if original
    SellerExportAsyncWorkflow.singleton_class.send(:private, :finalize_failure!)
  end

  test "timeout or unknown render error retains occupancy even after the Ruby call unwinds" do
      [ Timeout::Error, RuntimeError ].each do |error_class|
        context = extra_shop
        admission = request(**context.except(:application))
        SellerExportAsyncWorkflow.define_singleton_method(:render) { |*| raise error_class }
        assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
        ActsAsTenant.with_tenant(context[:shop]) do
          assert SellerExportRenderClaim.sole.failed_at
          assert_nil admission.reload.released_at
        end
        assert_equal :duplicate, execute(admission)
        assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(**context.except(:application)) }
      end
    end

  test "5001 sources reject the whole capture before any rendering or upload" do
    ActsAsTenant.with_tenant(@shop) do
      ProfessionalCustomer.insert_all!(5_000.times.map { |index|
        { shop_id: @shop.id, name: "Synthetic #{index}", created_at: Time.current, updated_at: Time.current }
      })
    end
    admission = request(domain: "professional_customers")
    hook_render { flunk "over limit must not render" }
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 0, SellerProfessionalCustomerExport.count
      assert_nil SellerExportRenderClaim.sole.blob_id
    end
  end

  test "database session reset cannot publish or release even when rendering returns normally" do
    admission = request
    hook_render { ApplicationRecord.connection.reconnect! }
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    ActsAsTenant.with_tenant(@shop) do
      assert SellerExportRenderClaim.sole.failed_at
      assert_nil admission.reload.released_at
      assert_equal 0, SellerOrderExport.count
    end
    assert_equal :duplicate, execute(admission)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request }
  end

  test "known error wrapping a database failure remains uncertain and does not release" do
    admission = request
    hook_render do
      raise SellerExportAsyncWorkflow::Unavailable, cause: ActiveRecord::ConnectionNotEstablished.new
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { execute(admission) }
    ActsAsTenant.with_tenant(@shop) do
      assert SellerExportRenderClaim.sole.failed_at
      assert_nil admission.reload.released_at
    end
    assert_equal :duplicate, execute(admission)
  end

  test "duplicate independent workers start only one renderer while original is still alive" do
    admission = request
    ready_read, ready_write = IO.pipe
    finish_read, finish_write = IO.pipe
    ApplicationRecord.connection_pool.disconnect!
    pid = fork do
      ready_read.close
      finish_write.close
      hook_render { ready_write.puts("rendering"); ready_write.close; finish_read.gets }
      execute(admission)
      exit! 0
    end

    ready_write.close
    finish_read.close
    assert_equal "rendering\n", Timeout.timeout(30) { ready_read.gets }
    hook_render { flunk "duplicate job must never enter renderer" }
    assert_equal :duplicate, execute(admission)
    assert_equal 1, Process.kill(0, pid)
    finish_write.puts("finish")
    Timeout.timeout(30) { Process.wait(pid) }
    assert_predicate $?, :success?
    pid = nil
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
    [ ready_read, ready_write, finish_read, finish_write ].compact.each { it.close unless it.closed? }
  end

  test "two live render invocations hold both global slots and block a third shop" do
    second_context = extra_shop
    third_context = extra_shop
    first = request
    second = request(**second_context.except(:application))
    children = []
    ApplicationRecord.connection_pool.disconnect!
    [ first, second ].each do |admission|
      ready_read, ready_write = IO.pipe
      finish_read, finish_write = IO.pipe
      pid = fork do
        ready_read.close
        finish_write.close
        hook_render { ready_write.puts("rendering"); ready_write.close; finish_read.gets }
        execute(admission)
        exit! 0
      end
      ready_write.close
      finish_read.close
      children << [ pid, ready_read, finish_write ]
    end
    Timeout.timeout(30) { children.each { |_, ready, _| assert_equal "rendering\n", ready.gets } }
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(**third_context.except(:application)) }
    assert_equal :duplicate, execute(first)
    assert_equal :duplicate, execute(second)
    children.each { |_, _, finish| finish.puts("finish"); finish.close }
    children.each do |entry|
      Timeout.timeout(30) { Process.wait(entry[0]) }
      entry[0] = nil
      assert_predicate $?, :success?
    end
    third = request(**third_context.except(:application))
    assert_equal :published, execute(third)
  ensure
    children&.each do |pid, ready, finish|
      if pid
        Process.kill("KILL", pid)
        Process.wait(pid)
      end
      [ ready, finish ].each { it.close unless it.closed? }
    end
  end

  test "connection loss and process crash during render leave unique claim and occupied slot permanently closed" do
    admission = request
    ready_read, ready_write = IO.pipe
    wait_read, wait_write = IO.pipe
    ApplicationRecord.connection_pool.disconnect!
    pid = fork do
      ready_read.close
      wait_write.close
      hook_render do
        ready_write.puts(ApplicationRecord.connection.select_value("SELECT pg_backend_pid()"))
        ready_write.close
        wait_read.gets
      end

      execute(admission)
      exit! 0
    end
    ready_write.close
    wait_read.close
    backend = Timeout.timeout(30) { ready_read.gets }.to_i
    sql = ApplicationRecord.sanitize_sql_array([
      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid = ? AND datname = current_database()", backend
    ])
    assert_equal true, ApplicationRecord.connection.select_value(sql)
    assert_equal :duplicate, execute(admission)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request }
    Process.kill("KILL", pid)
    Process.wait(pid)
    pid = nil
    assert_equal :duplicate, execute(admission)
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
    [ ready_read, ready_write, wait_read, wait_write ].compact.each { it.close unless it.closed? }
  end

  test "live renderer keeps occupancy after connection loss even when it reconnects and later encounters certain logout" do
    admission = request
    ready_read, ready_write = IO.pipe
    finish_read, finish_write = IO.pipe
    ApplicationRecord.connection_pool.disconnect!
    pid = fork do
      ready_read.close
      finish_write.close
      hook_render do
        ready_write.puts(ApplicationRecord.connection.select_value("SELECT pg_backend_pid()"))
        ready_write.close
        finish_read.gets
        ApplicationRecord.connection.reconnect!
        @session.destroy!
      end
      begin
        execute(admission)
        exit! 1
      rescue SellerExportAsyncWorkflow::Unavailable
        exit! 0
      end
    end
    ready_write.close
    finish_read.close
    backend = Timeout.timeout(30) { ready_read.gets }.to_i
    sql = ApplicationRecord.sanitize_sql_array([
      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid = ? AND datname = current_database()", backend
    ])
    assert_equal true, ApplicationRecord.connection.select_value(sql)
    assert_equal 1, Process.kill(0, pid)
    assert_equal :duplicate, execute(admission)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request }
    finish_write.puts("finish")
    Timeout.timeout(30) { Process.wait(pid) }
    assert_predicate $?, :success?
    pid = nil
    ActsAsTenant.with_tenant(@shop) do
      assert SellerExportRenderClaim.sole.failed_at
      assert_nil admission.reload.released_at
      assert admission.seller_export_render_slot_id
      assert_equal 0, SellerOrderExport.count
    end
    assert_equal :duplicate, execute(admission)
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
    [ ready_read, ready_write, finish_read, finish_write ].compact.each { it.close unless it.closed? }
  end

  test "real separate Solid Queue relay retries an envelope after stalled dispatch but never a claimed render" do
    isolated_queue!
    admission = request
    assert_equal 0, SolidQueue::Job.where(class_name: "SellerExportRenderJob").count
    SellerExportOutboxRelay.call!
    @jobs = SolidQueue::Job.where(class_name: "SellerExportRenderJob").pluck(:id)
    assert_equal 1, @jobs.size
    job = SolidQueue::Job.find(@jobs.first)
    assert_equal admission.id, job.arguments.fetch("arguments").first
    travel 2.minutes do
      SellerExportOutboxRelay.call!
      @jobs = SolidQueue::Job.where(class_name: "SellerExportRenderJob").pluck(:id)
      assert_equal 2, @jobs.size
    end
    assert_equal :published, ActiveJob::Base.execute(job.arguments)
    travel(5.minutes) { SellerExportOutboxRelay.call! }
    assert_equal 2, SolidQueue::Job.where(class_name: "SellerExportRenderJob").count
    assert_equal :duplicate, SellerExportRenderJob.new.perform(admission.id, admission.fencing_token)
  end

  test "failed enqueue never consumes outbox permanently and retry only sends an envelope" do
    isolated_queue!
    admission = request
    original = SolidQueue::Job.method(:enqueue)
    SolidQueue::Job.define_singleton_method(:enqueue) { |*| raise IOError, "Synthetic queue outage" }
    assert_raises(IOError) { SellerExportOutboxRelay.call! }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerExportRenderClaim.count }
    SolidQueue::Job.define_singleton_method(:enqueue, original)
    travel(2.minutes) { SellerExportOutboxRelay.call! }
    @jobs = SolidQueue::Job.where(class_name: "SellerExportRenderJob").pluck(:id)
    assert_equal 1, @jobs.size
    assert_equal :published, ActiveJob::Base.execute(SolidQueue::Job.find(@jobs.first).arguments)
    assert_equal :duplicate, execute(admission)
  ensure
    SolidQueue::Job.define_singleton_method(:enqueue, original) if original
  end

  test "redundant independent relays race safely on one business outbox" do
    isolated_queue!
    request
    children = []
    ApplicationRecord.connection_pool.disconnect!
    SolidQueue::Record.connection_pool.disconnect!
    2.times do
      ready_read, ready_write = IO.pipe
      start_read, start_write = IO.pipe
      pid = fork do
        ready_read.close
        start_write.close
        ready_write.puts("ready")
        ready_write.close
        start_read.gets
        SellerExportOutboxRelay.call!
        exit! 0
      end
      ready_write.close
      start_read.close
      children << [ pid, ready_read, start_write ]
    end
    Timeout.timeout(30) { children.each { |_, ready, _| assert_equal "ready\n", ready.gets } }
    children.each { |_, _, start| start.puts("start"); start.close }
    children.each do |pid, _, _|
      Timeout.timeout(30) { Process.wait(pid) }
      assert_predicate $?, :success?
    end
    children.each { |entry| entry[0] = nil }
    @jobs = SolidQueue::Job.where(class_name: "SellerExportRenderJob").pluck(:id)
    assert_equal 1, @jobs.size
  ensure
    children&.each do |pid, ready, start|
      if pid
        Process.kill("KILL", pid)
        Process.wait(pid)
      end
      [ ready, start ].each { it.close unless it.closed? }
    end
  end

  private
    def assert_failure_released(admission)
      ActsAsTenant.without_tenant do
        claim = SellerExportRenderClaim.find_by!(seller_export_render_admission_id: admission.id)
        assert claim.failed_at
        assert_nil claim.published_at
        assert_nil claim.published_export_id
        assert_equal claim.failed_at, admission.reload.released_at
        assert_nil admission.seller_export_render_slot_id
      end
    end

    def isolated_queue!
      skip "Requires a separately configured isolated synthetic queue database" unless
        ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: "queue")
      SellerExportRenderJob.queue_adapter = :solid_queue
      assert_not_equal ApplicationRecord.connection_db_config.database, SolidQueue::Record.connection_db_config.database
    end

    def request(domain: "orders", format: "csv", actor: @owner, shop: @shop, session: @session)
      Current.session = session
      ActsAsTenant.with_tenant(shop) do
        SellerExportAdmissionWorkflow.request!(shop: shop, actor: actor, domain: domain, format: format,
          from: domain == "orders" ? (Date.current - 1).iso8601 : nil,
          to: domain == "orders" ? Date.current.iso8601 : nil)
      end
    end

    def extra_shop
      owner = User.create!(email_address: "async-extra-#{SecureRandom.hex(12)}@example.com",
        password: "password", email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      shop = Shop.create!(user: owner, seller_application: application, name: "Autre boutique synthétique")
      session = owner.sessions.create!
      Current.session = session
      ShopSelection.bootstrap!(user: owner, session: session)
      context = { actor: owner, application: application, shop: shop, session: Current.session }
      @extras << context
      context
    end

    def execute(admission)
      SellerExportAsyncWorkflow.run!(admission_id: admission.id, fencing_token: admission.fencing_token)
    end

    def exported(domain)
      ActsAsTenant.with_tenant(@shop) do
        (domain == "orders" ? SellerOrderExport : SellerProfessionalCustomerExport).sole
      end
    end

    def download(domain, export)
      Current.session = @session
      ActsAsTenant.with_tenant(@shop) do
        workflow = domain == "orders" ? SellerOrderExportWorkflow : SellerProfessionalCustomerExportWorkflow
        workflow.download!(id: export.id, shop: @shop, actor: @owner)
      end
    end

    def hook_render(&hook)
      original = @original_render
      SellerExportAsyncWorkflow.define_singleton_method(:render) do |admission, snapshot|
        hook.call(admission, snapshot)
        original.call(admission, snapshot)
      end
      SellerExportAsyncWorkflow.singleton_class.send(:private, :render)
    end
end

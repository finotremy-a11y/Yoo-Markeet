require "test_helper"
require "timeout"
require "stringio"

class PrivateExportCleanupJobTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_cleanup_setting = Rails.configuration.x.private_export_cleanup_enabled
    Rails.configuration.x.private_export_cleanup_enabled = true
    @owner = User.create!(email_address: "lot1-cleanup-#{SecureRandom.hex(10)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme synthétique")
    @session = @owner.sessions.create!
    Current.session = @session
    ShopSelection.bootstrap!(user: @owner, session: @session)
    @session.reload
    @exports = []
    @shared_attachments = []
    @state_ids = PrivateExportCleanupState.pluck(:id)
    @order_export = make_export(SellerOrderExport)
    @professional_export = make_export(SellerProfessionalCustomerExport)
  end

  teardown do
    Rails.configuration.x.private_export_cleanup_enabled = true
    @shared_attachments.each(&:delete)
    ActsAsTenant.with_tenant(@shop) do
      @exports.each do |export|
        job_for(export.class).new.send(:cleanup_export, export.id, at: 1.year.from_now, restore: false)
      end
      SellerOrderExportEvent.where(shop_id: @shop.id).delete_all
      SellerProfessionalCustomerExportEvent.where(shop_id: @shop.id).delete_all
    end
    PrivateExportCleanupState.where.not(id: @state_ids).delete_all
    @session.delete
    @shop.delete
    @application.delete
    @owner.delete
    Current.reset
    Rails.configuration.x.private_export_cleanup_enabled = @previous_cleanup_setting
  end

  test "closed or unset cleanup guard refuses entry points without deleting either domain" do
    [ false, nil ].each do |setting|
      Rails.configuration.x.private_export_cleanup_enabled = setting
      assert_raises(PrivateExportCleanupJob::DisabledError) { SellerOrderExportCleanupJob.perform_now }
      assert_raises(PrivateExportCleanupJob::DisabledError) { SellerProfessionalCustomerExportCleanupJob.perform_now }
      assert_raises(PrivateExportCleanupJob::DisabledError) { SellerOrderExportCleanupJob.discard_after_restore! }
      assert_raises(PrivateExportCleanupJob::DisabledError) { PrivateExportCleanupMonitorJob.perform_now }
      assert_raises(PrivateExportCleanupJob::DisabledError) do
        SellerOrderExportCleanupJob.new.send(:cleanup_export, @order_export.id, at: 1.year.from_now, restore: false)
      end
      assert @order_export.file.blob.service.exist?(@order_export.file.blob.key)
      assert @professional_export.file.blob.service.exist?(@professional_export.file.blob.key)
      assert_equal @state_ids, PrivateExportCleanupState.pluck(:id)
    end
  end

  test "deadline is exact metrics are domain-specific and a repeated run is idempotent" do
    deadline = @order_export.expires_at
    travel_to(deadline - 1.second, with_usec: true) do
      state = SellerOrderExportCleanupJob.new.perform
      assert_equal 0, state.deleted_count
      assert @order_export.file.blob.service.exist?(@order_export.file.blob.key)
    end
    travel_to(deadline, with_usec: true) do
      state = SellerOrderExportCleanupJob.new.perform
      assert_equal 1, state.deleted_count
      assert_equal 0, state.failed_count
      assert_equal 0, state.pending_count
      assert_equal Time.current, state.last_success_at
      assert_operator state.duration_ms, :>=, 0
      assert_nil state.oldest_due_at
      assert_not @order_export.file.blob.service.exist?(@order_export.file.blob.key)
      assert @professional_export.file.blob.service.exist?(@professional_export.file.blob.key)
      assert_equal 0, SellerOrderExportCleanupJob.new.perform.deleted_count
    end
    travel_to(@professional_export.expires_at, with_usec: true) do
      assert_equal 1, SellerProfessionalCustomerExportCleanupJob.new.perform.deleted_count
    end
  end

  test "one storage error does not block other files and the next pass resumes it" do
    second = make_export(SellerOrderExport)
    service = @order_export.file.blob.service
    broken_key = @order_export.file.blob.key
    original_delete = service.method(:delete)
    service.define_singleton_method(:delete) do |key|
      raise IOError, "Synthetic storage failure" if key == broken_key

      original_delete.call(key)
    end
    at = 2.days.from_now
    assert_raises(PrivateExportCleanupJob::PartialFailure) { SellerOrderExportCleanupJob.new.perform(at: at) }
    state = PrivateExportCleanupState.find_by!(domain: "orders")
    assert_equal 1, state.failed_count
    assert_equal 1, state.deleted_count
    assert_equal 1, state.pending_count
    assert_nil state.last_success_at
    assert service.exist?(broken_key)
    assert_not service.exist?(second.file.blob.key)
    assert_equal "orders", state.domain
    assert_includes state.alerts(at: at), "partial_failure"
    service.define_singleton_method(:delete, original_delete)
    state = SellerOrderExportCleanupJob.new.perform(at: at)
    assert_equal 1, state.retry_runs
    assert_equal 0, state.failed_count
    assert_equal 1, state.deleted_count
    assert_equal 0, state.pending_count
    assert state.last_success_at
    assert_not service.exist?(broken_key)
  ensure
    service.define_singleton_method(:delete, original_delete) if original_delete
  end

  test "bounded rotation passes a shared blob and does not starve later exports" do
    shared = ActiveStorage::Attachment.create!(record: @order_export, name: "synthetic_shared", blob: @order_export.file.blob)
    @shared_attachments << shared
    ActsAsTenant.with_tenant(@shop) do
      rows = Array.new(PrivateExportCleanupJob::BATCH_SIZE) do
        { shop_id: @shop.id, user_id: @owner.id, session_id: @session.id, shop_context_version: 0,
          source_count: 0, expires_at: 1.day.ago }
      end
      ids = SellerOrderExport.insert_all!(rows, returning: %w[id]).rows.flatten
      @exports.concat(SellerOrderExport.where(id: ids).to_a)
    end
    assert_raises(PrivateExportCleanupJob::PartialFailure) { SellerOrderExportCleanupJob.new.perform(at: 2.days.from_now) }
    state = PrivateExportCleanupState.find_by!(domain: "orders")
    assert_equal 499, state.deleted_count
    assert_equal 1, state.failed_count
    assert_equal 2, state.pending_count
    assert @order_export.file.blob.service.exist?(@order_export.file.blob.key)
    assert_raises(PrivateExportCleanupJob::PartialFailure) { SellerOrderExportCleanupJob.new.perform(at: 2.days.from_now) }
    assert_equal 1, state.reload.deleted_count
    assert_equal 1, state.pending_count
    assert_equal 1, state.retry_runs
  end

  test "monitor detects overdue files and absence of successful cleanup at the threshold" do
    at = Time.current
    state = PrivateExportCleanupState.create!(domain: "orders", monitoring_started_at: at - 15.minutes)
    @order_export.update_columns(expires_at: at - 15.minutes)
    reports = capture_reports do
      PrivateExportCleanupMonitorJob.new.perform(at: at - 1.second)
    end
    assert_not reports.any? { |_, options| options[:context][:alert_code] == "no_success" }
    reports = capture_reports { PrivateExportCleanupMonitorJob.new.perform(at: at) }
    codes = reports.filter_map { |_, options| options[:context][:alert_code] }
    assert_includes codes, "no_success"
    assert_includes codes, "overdue"
    assert_includes codes, "not_initialized"
    assert_nil state.reload.last_success_at
    assert @order_export.file.blob.service.exist?(@order_export.file.blob.key)
  end

  test "invalidation after expiration does not postpone the overdue alert" do
    at = Time.current
    PrivateExportCleanupState.create!(domain: "orders", monitoring_started_at: at, last_success_at: at)
    @order_export.update_columns(expires_at: at - 15.minutes, invalidated_at: at)
    reports = capture_reports { PrivateExportCleanupMonitorJob.new.perform(at: at) }
    assert reports.any? { |_, options| options[:context] == { export_domain: "orders", alert_code: "overdue" } }
  end

  test "concurrent workers serialize by domain and delete the physical file only once" do
    service = @order_export.file.blob.service
    key = @order_export.file.blob.key
    original_delete = service.method(:delete)
    entered = Queue.new
    release = Queue.new
    deletions = Queue.new
    workers = []
    service.define_singleton_method(:delete) do |candidate|
      if candidate == key
        deletions << candidate
        entered << true
        Timeout.timeout(15) { release.pop }
      end
      original_delete.call(candidate)
    end
    workers << worker { SellerOrderExportCleanupJob.new.perform(at: 2.days.from_now) }
    Timeout.timeout(10) { entered.pop }
    workers << worker { SellerOrderExportCleanupJob.new.perform(at: 2.days.from_now) }
    assert_nil Timeout.timeout(10) { workers.last.value }
    release << true
    state = Timeout.timeout(15) { workers.first.value }
    assert_equal 1, state.deleted_count
    assert_equal 1, deletions.size
    assert_not service.exist?(key)
  ensure
    release << true if release
    workers&.each { it.join(20) }
    service.define_singleton_method(:delete, original_delete) if original_delete
  end

  test "cleanup waits for an actual download transaction before removing its bytes" do
    queue = Queue.new
    thread = nil
    previous_export_setting = Rails.configuration.x.seller_order_export_enabled
    Rails.configuration.x.seller_order_export_enabled = true
    ActsAsTenant.with_tenant(@shop) do
      SellerOrderExport.transaction do
        assert_equal "synthetic", SellerOrderExportWorkflow.download!(
          id: @order_export.id, shop: @shop, actor: @owner)
        thread = worker do
          queue << ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
          SellerOrderExportCleanupJob.new.perform(at: 2.days.from_now)
        end
        pid = Timeout.timeout(10) { queue.pop }
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
        ActiveRecord::Base.uncached do
          Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
        end
        assert @order_export.file.blob.service.exist?(@order_export.file.blob.key)
      end
    end
    assert_equal 1, Timeout.timeout(15) { thread.value }.deleted_count
    assert_not @order_export.file.blob.service.exist?(@order_export.file.blob.key)
  ensure
    thread&.join(20)
    Rails.configuration.x.seller_order_export_enabled = previous_export_setting
  end

  private
    def make_export(model)
      export = ActsAsTenant.with_tenant(@shop) do
        model.create!(shop: @shop, user: @owner, session: @session,
          shop_context_version: @session.shop_context_version, source_count: 0, expires_at: 1.day.from_now,
          ready_at: Time.current).tap do |record|
          record.file.attach(io: StringIO.new("synthetic"), filename: "synthetic.csv",
            content_type: "text/csv", identify: false, metadata: { analyzed: true })
        end
      end
      @exports << export
      export
    end

    def job_for(model)
      model == SellerOrderExport ? SellerOrderExportCleanupJob : SellerProfessionalCustomerExportCleanupJob
    end

    def worker(&block)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { block.call }
      ensure
        Current.reset
      end
    end

    def capture_reports
      reports = []
      reporter = Rails.error
      original = reporter.method(:report)
      reporter.define_singleton_method(:report) { |error, **options| reports << [ error, options ] }
      yield
      reports
    ensure
      reporter.define_singleton_method(:report, original) if original
    end
end

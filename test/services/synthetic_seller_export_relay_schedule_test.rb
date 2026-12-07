if ENV["SYNTHETIC_RELAY_TOKEN"] && !ENV["SYNTHETIC_RELAY_TOKEN"].empty?
  token = ENV.fetch("SYNTHETIC_RELAY_TOKEN")
  raise "Unsafe synthetic token" unless token.match?(/\A[0-9a-f]{32}\z/)
  %w[business queue].each do |role|
    key = role == "business" ? "DATABASE_URL" : "SYNTHETIC_RELAY_QUEUE_URL"
    expected = "postgresql:///yoo_sched_#{token}_#{role}_test?host=/var/run/postgresql"
    raise "Unsafe synthetic database URL" unless ENV[key] == expected
  end
end

require "test_helper"
require "timeout"

class SyntheticSellerExportRelayScheduleTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  setup do
    skip "Explicit isolated relay exercise only" unless ENV["SYNTHETIC_RELAY_TOKEN"].present?

    verify_scope!
    @settings = Rails.configuration.x
    assert_equal false, @settings.seller_export_async_admission_enabled
    assert_equal false, @settings.seller_export_async_worker_enabled
    assert_equal false, @settings.seller_professional_customer_export_enabled
    assert_equal false, @settings.private_export_cleanup_enabled

    @owner = User.create!(email_address: "relay-#{SecureRandom.hex(12)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Boutique synthétique")
    @token = SecureRandom.uuid
    now = Time.current
    ActsAsTenant.without_tenant do
      @admission_id = SellerExportRenderAdmission.insert_all!([ {
        shop_id: @shop.id, user_id: @owner.id, captured_session_id: 1, shop_context_version: 1,
        seller_export_render_slot_id: 1, domain: "professional_customers", format: "csv",
        fencing_token: @token, created_at: now, updated_at: now
      } ]).rows.first.first
      SellerExportOutbox.create!(shop: @shop, seller_export_render_admission_id: @admission_id, dispatch_after: now)
    end
    @original_render_adapter = SellerExportRenderJob.queue_adapter
    @original_relay_adapter = SellerExportOutboxRelayJob.queue_adapter
    SellerExportRenderJob.queue_adapter = :solid_queue
    SellerExportOutboxRelayJob.queue_adapter = :solid_queue
    %i[seller_export_async_admission_enabled seller_export_async_worker_enabled].each do |method|
      @settings.define_singleton_method(method) { true }
    end
  end

  teardown do
    @unblock&.push(true)
    Timeout.timeout(15) { @scheduler&.stop }
    Timeout.timeout(15) { @worker&.stop }
  ensure
    SellerExportRenderJob.define_singleton_method(:perform_later, @original_enqueue) if @original_enqueue
    SellerExportRenderJob.queue_adapter = @original_render_adapter if @original_render_adapter
    SellerExportOutboxRelayJob.queue_adapter = @original_relay_adapter if @original_relay_adapter
    if @settings
      %i[seller_export_async_admission_enabled seller_export_async_worker_enabled
        seller_professional_customer_export_enabled].each do |method|
        @settings.singleton_class.remove_method(method) if @settings.singleton_class.instance_methods(false).include?(method)
      end
    end
  end

  test "recurring separate queue relay survives enqueue failures and concurrent duplicate deliveries" do
    @original_enqueue = SellerExportRenderJob.method(:perform_later)
    mutex = Mutex.new
    state = { mode: :before_enqueue }
    entered = Queue.new
    @unblock = Queue.new
    original = @original_enqueue
    unblock = @unblock
    SellerExportRenderJob.define_singleton_method(:perform_later) do |*arguments|
      mode = mutex.synchronize { state[:mode] }
      raise IOError, "synthetic enqueue failure" if mode == :before_enqueue
      if mode == :block
        entered << true
        unblock.pop
      end
      job = original.call(*arguments)
      raise IOError, "synthetic lost acknowledgement" if mode == :after_enqueue

      job
    end

    task = SolidQueue::RecurringTask.from_configuration("synthetic_seller_export_relay",
      class: "SellerExportOutboxRelayJob", queue: "synthetic_relay", schedule: "*/1 * * * * *")
    assert_predicate task, :valid?
    @scheduler = SolidQueue::Scheduler.new(recurring_tasks: [ task ], dynamic_tasks_enabled: false)
    @worker = SolidQueue::Worker.new(queues: [ "synthetic_relay" ], threads: 2, polling_interval: 0.05)
    @scheduler.start
    @worker.start

    eventually { failed_relays >= 1 }
    assert_empty render_jobs
    assert_no_claim_or_export
    mutex.synchronize { state[:mode] = :none }
    make_dispatch_due
    eventually { render_jobs.size == 1 }
    eventually { recurring_count >= 2 && finished_relays >= 1 }

    mutex.synchronize { state[:mode] = :after_enqueue }
    failures = failed_relays
    make_dispatch_due
    eventually { render_jobs.size == 2 && failed_relays > failures }
    mutex.synchronize { state[:mode] = :none }
    make_dispatch_due
    eventually { render_jobs.size == 3 }

    mutex.synchronize { state[:mode] = :block }
    make_dispatch_due
    deliveries = 2.times.map { SellerExportOutboxRelayJob.set(queue: "synthetic_relay").perform_later.job_id }
    Timeout.timeout(15) { entered.pop }
    eventually do
      SolidQueue::Job.where(active_job_id: deliveries).where.not(finished_at: nil).exists?
    end
    assert_equal 3, render_jobs.size
    mutex.synchronize { state[:mode] = :none }
    @unblock.push(true)
    eventually { render_jobs.size == 4 }
    assert_equal [ [ @admission_id, @token ] ], render_jobs.map { it.arguments.fetch("arguments") }.uniq
    assert_no_claim_or_export
    ActsAsTenant.without_tenant do
      assert_nil SellerExportRenderAdmission.find(@admission_id).released_at
      assert_equal 1, SellerExportOutbox.where(seller_export_render_admission_id: @admission_id).count
    end
    assert_equal false, @settings.private_export_cleanup_enabled
    assert_equal false, @settings.seller_professional_customer_export_enabled
    assert_equal false, @settings.method(:method_missing).call(:seller_export_async_admission_enabled)
    assert_equal false, @settings.method(:method_missing).call(:seller_export_async_worker_enabled)

    Timeout.timeout(15) { @scheduler.stop }
    @scheduler = nil
    Timeout.timeout(15) { @worker.stop }
    @worker = nil
    claim = ActsAsTenant.without_tenant do
      SellerExportRenderClaim.create!(shop: @shop, seller_export_render_admission_id: @admission_id,
        owner_token: SecureRandom.uuid, fencing_token: @token)
    end
    original_claim = claim.attributes
    @settings.define_singleton_method(:seller_professional_customer_export_enabled) { true }
    render_jobs.each { |job| assert_equal :duplicate, ActiveJob::Base.execute(job.arguments) }
    ActsAsTenant.without_tenant do
      assert_equal original_claim, claim.reload.attributes
      assert_nil SellerExportRenderAdmission.find(@admission_id).released_at
      assert_equal 0, SellerProfessionalCustomerExport.where(shop_id: @shop.id).count
      assert_equal 0, ActiveStorage::Blob.count
    end
    assert_equal false, @settings.method(:method_missing).call(:seller_professional_customer_export_enabled)
  end

  private
    def verify_scope!
      token = ENV.fetch("SYNTHETIC_RELAY_TOKEN")
      raise "Unsafe synthetic token" unless Rails.env.test? && token.match?(/\A[0-9a-f]{32}\z/)

      root = File.expand_path(ENV.fetch("SYNTHETIC_RELAY_ROOT"))
      expected = Rails.root.join(".synthetic-relay-#{token}").to_s
      raise "Unsafe synthetic root" unless root == expected && File.realpath(root) == root &&
        File.stat(root).uid == Process.uid && File.stat(root).mode & 0o777 == 0o700 &&
        !File.symlink?(File.join(root, "owner")) && File.read(File.join(root, "owner")) == token
      raise "Unexpected test storage" unless File.expand_path(ActiveStorage::Blob.service.root) == "#{root}/storage"

      queue_url = ENV.fetch("SYNTHETIC_RELAY_QUEUE_URL")
      SolidQueue::Record.establish_connection(queue_url)
      [ [ ApplicationRecord, "business" ], [ SolidQueue::Record, "queue" ] ].each do |model, role|
        connection = model.connection
        name = "yoo_sched_#{token}_#{role}_test"
        proof = connection.select_rows(<<~SQL).sole
          SELECT current_database(), current_user, pg_get_userbyid(datdba),
                 shobj_description(oid, 'pg_database'), inet_server_addr()::text
          FROM pg_database WHERE datname = current_database()
        SQL
        raise "Unsafe synthetic database" unless proof == [ name, ENV.fetch("USER"), ENV.fetch("USER"), token, nil ] &&
          model.connection_db_config.host == "/var/run/postgresql"
      end
    end

    def eventually
      Timeout.timeout(20) do
        loop do
          return if yield
          sleep 0.05
        end
      end
    end

    def render_jobs
      SolidQueue::Job.where(class_name: "SellerExportRenderJob").order(:id).to_a
    end

    def failed_relays
      SolidQueue::FailedExecution.joins(:job).where(solid_queue_jobs: { class_name: "SellerExportOutboxRelayJob" }).count
    end

    def finished_relays
      SolidQueue::Job.where(class_name: "SellerExportOutboxRelayJob").where.not(finished_at: nil).count
    end

    def recurring_count
      SolidQueue::RecurringExecution.where(task_key: "synthetic_seller_export_relay").count
    end

    def make_dispatch_due
      ActsAsTenant.without_tenant do
        SellerExportOutbox.where(seller_export_render_admission_id: @admission_id).update_all(dispatch_after: 1.second.ago)
      end
    end

    def assert_no_claim_or_export
      ActsAsTenant.without_tenant do
        assert_equal 0, SellerExportRenderClaim.where(seller_export_render_admission_id: @admission_id).count
        assert_equal 0, SellerProfessionalCustomerExport.where(shop_id: @shop.id).count
      end
    end
end

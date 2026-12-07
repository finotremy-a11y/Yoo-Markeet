require "test_helper"
require "timeout"

class SellerExportAdmissionWorkflowTest < ActiveSupport::TestCase
  self.use_transactional_tests = false
  parallelize(workers: 1)

  setup do
    @settings = %i[seller_export_async_admission_enabled seller_order_export_enabled seller_professional_customer_export_enabled]
      .to_h { |key| [ key, Rails.configuration.x.public_send(key) ] }
    @settings.each_key { |key| Rails.configuration.x.public_send("#{key}=", true) }
    @owners, @applications, @shops, @sessions = [], [], [], []
    3.times do
      owner = User.create!(email_address: "admission-#{SecureRandom.hex(12)}@example.com",
        password: "password", email_verified_at: Time.current, seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      shop = Shop.create!(user: owner, seller_application: application, name: "Boutique synthétique")
      session = owner.sessions.create!
      Current.session = session
      ShopSelection.bootstrap!(user: owner, session: session)
      @owners << owner
      @applications << application
      @shops << shop
      @sessions << Current.session
    end
    Current.reset
  end

  teardown do
    # Only these synthetic test admissions are removed; production has no release API.
    ActsAsTenant.without_tenant do
      SellerExportOutbox.where(shop_id: @shops.map(&:id)).delete_all
      SellerExportRenderAdmission.where(shop_id: @shops.map(&:id)).delete_all
    end
    if @membership
      ActsAsTenant.with_tenant(@shops[0]) do
        ShopStaffPermission.where(shop_staff_membership_id: @membership.id).delete_all
        @membership.delete
      end
    end
    @sessions.each { |session| Session.where(id: session.id).delete_all }
    @shops.each(&:delete)
    @applications.each(&:delete)
    @owners.each(&:delete)
    @settings.each { |key, value| Rails.configuration.x.public_send("#{key}=", value) }
    Current.reset
  end

  test "closed admission guard and closed domain guard cause no reservation" do
    Rails.configuration.x.seller_export_async_admission_enabled = false
    assert_no_difference "admission_count" do
      assert_raises(SellerExportAdmissionWorkflow::Disabled) { request(0) }
    end
    Rails.configuration.x.seller_export_async_admission_enabled = true
    Rails.configuration.x.seller_order_export_enabled = false
    assert_no_difference "admission_count" do
      assert_raises(Pundit::NotAuthorizedError) { request(0) }
    end
  end

  test "admission stores only request context and does not render enqueue or publish" do
    ActsAsTenant.without_tenant do
      assert_no_difference [ "ActiveStorage::Blob.count", "SellerOrderExport.count",
        "SellerProfessionalCustomerExport.count", "SellerOrderExportEvent.count",
        "SellerProfessionalCustomerExportEvent.count" ] do
        admission = request(0)
        assert_equal @sessions[0].id, admission.captured_session_id
        assert_equal @sessions[0].shop_context_version, admission.shop_context_version
        assert_equal "orders", admission.domain
        assert_equal "pdf", admission.format
        assert_equal Date.current - 1, admission.from_date
        assert_equal Date.current, admission.to_date
        assert_nil admission.membership_id
        assert_raises(ActiveRecord::ReadOnlyRecord) { admission.destroy! }
        assert_raises(ActiveRecord::ReadOnlyRecord) { admission.delete }
        assert_raises(ActiveRecord::ReadOnlyRecord) { admission.update!(format: "csv") }
      end
    end
  end

  test "same shop cannot reserve another domain and third shop explicitly saturates" do
    first = request(0)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(0, domain: "professional_customers") }
    second = request(1, domain: "professional_customers")
    assert_not_equal first.fencing_token, second.fencing_token
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(2) }
    assert_equal 2, admission_count
    assert_equal [ 1, 2 ], ActsAsTenant.without_tenant {
      SellerExportRenderAdmission.order(:seller_export_render_slot_id).pluck(:seller_export_render_slot_id)
    }
    ActsAsTenant.with_tenant(@shops[0]) do
      assert_equal [ first.id ], SellerExportRenderAdmission.pluck(:id)
      assert_nil SellerExportRenderAdmission.find_by(id: second.id)
    end
  end

  test "session termination and arbitrarily old admission never free the slot" do
    admission = request(0)
    captured_id = @sessions[0].id
    @sessions[0].destroy!
    ActsAsTenant.without_tenant do
      SellerExportRenderAdmission.where(id: admission.id).update_all(created_at: 10.years.ago)
      admission.reload
      assert_nil admission.session_id
      assert_equal captured_id, admission.captured_session_id
    end
    @sessions[0] = @owners[0].sessions.create!
    Current.session = @sessions[0]
    ShopSelection.bootstrap!(user: @owners[0], session: @sessions[0])
    @sessions[0] = Current.session
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(0) }
    request(1)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(2) }
  end

  test "worker style missing request snapshot cannot hide a persisted A B A switch" do
    stale = @sessions[0].dup
    stale.id = @sessions[0].id
    @sessions[0].update_columns(selected_shop_id: @shops[1].id, shop_context_version: stale.shop_context_version + 1)
    @sessions[0].update_columns(selected_shop_id: @shops[0].id, shop_context_version: stale.shop_context_version + 2)
    @sessions[0] = stale
    assert_nil Current.shop_context_snapshot
    assert_no_difference "admission_count" do
      assert_raises(ShopSelection::StaleContext) { request(0) }
    end
  end

  test "wrong selected shop wrong actor and expired session cannot reserve" do
    @sessions[0].update!(selected_shop_id: @shops[1].id)
    assert_no_difference "admission_count" do
      assert_raises(Pundit::NotAuthorizedError) { request(0) }
    end
    @sessions[0].update!(selected_shop_id: @shops[0].id)
    assert_no_difference "admission_count" do
      assert_raises(Pundit::NotAuthorizedError) { request(0, actor: @owners[1]) }
    end
    @sessions[0].update_columns(created_at: 31.days.ago)
    assert_no_difference "admission_count" do
      assert_raises(Pundit::NotAuthorizedError) { request(0) }
    end
  end

  test "staff needs both rights and exact permission identities are captured" do
    ActsAsTenant.with_tenant(@shops[0]) do
      @membership = ShopStaffMembership.create!(user: @owners[1], accepted_at: Time.current)
      export_permission = @membership.permissions.create!(permission: "exports",
        granted_by: @owners[0], granted_at: Time.current)
      @sessions[1].update!(selected_shop_id: @shops[0].id, shop_context_version: 2)
      assert_raises(Pundit::NotAuthorizedError) { request(0, actor: @owners[1], session: @sessions[1]) }
      domain_permission = @membership.permissions.create!(permission: "orders",
        granted_by: @owners[0], granted_at: Time.current)
      admission = request(0, actor: @owners[1], session: @sessions[1])
      assert_equal @membership.id, admission.membership_id
      assert_equal domain_permission.id, admission.domain_permission_id
      assert_equal export_permission.id, admission.exports_permission_id
    end
  end

  test "invalid requests and surrounding transactions never reserve" do
    assert_no_difference "admission_count" do
      assert_raises(SellerExportAdmissionWorkflow::InvalidRequest) { request(0, domain: "indicators") }
      assert_raises(SellerExportAdmissionWorkflow::InvalidRequest) { request(0, format: "html") }
      assert_raises(SellerExportAdmissionWorkflow::InvalidRequest) { request(0, from: "2026-02-30") }
      assert_raises(SellerExportAdmissionWorkflow::InvalidRequest) { request(0, from: (Date.current - 90).iso8601) }
      ApplicationRecord.transaction do
        assert_raises(SellerExportAdmissionWorkflow::InvalidRequest) { request(0) }
      end
    end
  end

  test "database constraints independently prevent third slots duplicate shops and duplicate occupancy" do
    admission = request(0)
    attributes = admission.attributes.except("id").merge("fencing_token" => SecureRandom.uuid)
    [ attributes.merge("seller_export_render_slot_id" => 2),
      attributes.merge("shop_id" => @shops[1].id),
      attributes.merge("shop_id" => @shops[1].id, "seller_export_render_slot_id" => 3) ].each do |invalid|
      assert_raises(ActiveRecord::StatementInvalid) do
        ActsAsTenant.without_tenant { SellerExportRenderAdmission.insert_all!([ invalid ]) }
      end
    end
    assert_raises(ActiveRecord::StatementInvalid) { SellerExportRenderSlot.insert_all!([ { id: 3 } ]) }
    assert_equal 1, admission_count
  end

  test "three independent processes admit at most two globally" do
    results = concurrent_requests([ 0, 1, 2 ])
    assert_equal 2, results.count("admitted")
    assert_equal 1, results.count("saturated")
    assert_equal 2, admission_count
  end

  test "independent processes racing the same shop admit exactly one" do
    results = concurrent_requests([ 0, 0 ])
    assert_equal [ "admitted", "saturated" ], results.sort
    assert_equal 1, admission_count
  end

  test "terminated database connection and crashed admitting process never reclaim committed occupancy" do
    ApplicationRecord.connection_pool.disconnect!
    result_read, result_write = IO.pipe
    wait_read, wait_write = IO.pipe
    pid = fork do
      result_read.close
      wait_write.close
      ApplicationRecord.connection_pool.with_connection do |connection|
        admission = request(0)
        result_write.puts("#{connection.select_value('SELECT pg_backend_pid()')},#{admission.id}")
        result_write.close
        wait_read.gets
      end
      exit! 0
    end
    result_write.close
    wait_read.close
    backend, admission_id = Timeout.timeout(30) { result_read.gets }.split(",").map(&:to_i)
    connection = ApplicationRecord.connection
    sql = ApplicationRecord.sanitize_sql_array([
      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid = ? AND datname = current_database()", backend
    ])
    assert_equal true, connection.select_value(sql)
    assert_equal 1, Process.kill(0, pid)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(0) }
    Process.kill("KILL", pid)
    Process.wait(pid)
    pid = nil
    ActsAsTenant.with_tenant(@shops[0]) { assert SellerExportRenderAdmission.exists?(admission_id) }
    request(1)
    assert_raises(SellerExportAdmissionWorkflow::Saturated) { request(2) }
  ensure
    if pid
      Process.kill("KILL", pid)
      Process.wait(pid)
    end
    [ result_read, result_write, wait_read, wait_write ].compact.each { it.close unless it.closed? }
  end

  private
    def admission_count
      ActsAsTenant.without_tenant { SellerExportRenderAdmission.count }
    end

    def request(index, domain: "orders", format: "pdf", actor: @owners[index], session: @sessions[index],
      from: (Date.current - 1).iso8601)
      Current.session = session
      ActsAsTenant.with_tenant(@shops[index]) do
        SellerExportAdmissionWorkflow.request!(shop: @shops[index], actor: actor, domain: domain, format: format,
          from: domain == "orders" ? from : nil, to: domain == "orders" ? Date.current.iso8601 : nil)
      end
    end

    def concurrent_requests(indices)
      ApplicationRecord.connection_pool.disconnect!
      children = indices.map do |index|
        ready_read, ready_write = IO.pipe
        start_read, start_write = IO.pipe
        result_read, result_write = IO.pipe
        pid = fork do
          ready_read.close
          start_write.close
          result_read.close
          begin
            ApplicationRecord.connection_pool.with_connection do
              ready_write.puts("ready")
              start_read.gets
              request(index)
              result_write.puts("admitted")
            end
          rescue SellerExportAdmissionWorkflow::Saturated
            result_write.puts("saturated")
          rescue StandardError => error
            result_write.puts("#{error.class}: #{error.message}")
          ensure
            result_write.close
            ApplicationRecord.connection_pool.disconnect!
          end
          exit! 0
        end
        ready_write.close
        start_read.close
        result_write.close
        [ pid, ready_read, start_write, result_read ]
      end
      Timeout.timeout(30) { children.each { |_, ready, _, _| assert_equal "ready\n", ready.gets } }
      children.each { |_, _, start, _| start.puts("start"); start.close }
      Timeout.timeout(30) { children.map { |_, _, _, result| result.read.strip } }
    ensure
      children&.each do |pid, ready, start, result|
        [ ready, start, result ].each { it.close unless it.closed? }
        begin
          Timeout.timeout(5) { Process.wait(pid) }
        rescue Timeout::Error
          Process.kill("KILL", pid)
          Process.wait(pid)
        end
      end
    end
end

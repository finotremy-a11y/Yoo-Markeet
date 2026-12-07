require "test_helper"
require "csv"
require "pdf/reader"

class Seller::ExportRequestsControllerTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false
  parallelize(workers: 1)

  setup do
    @settings = %i[seller_export_async_admission_enabled seller_export_async_worker_enabled
      seller_order_export_enabled seller_professional_customer_export_enabled]
      .to_h { |key| [ key, Rails.configuration.x.public_send(key) ] }
    @settings.each_key { |key| Rails.configuration.x.public_send("#{key}=", true) }
    @actors = []
    @shops = []
    @applications = []
    @jobs = []
    @owner, @shop = new_shop
    @buyer = new_user
    ActsAsTenant.with_tenant(@shop) do
      point = FulfillmentPoint.create!(name: "Ferme", mode: "pickup", location: "Adresse fictive")
      slot = point.fulfillment_slots.create!(shop: @shop, starts_at: 2.days.from_now,
        ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
      @order = Order.create!(user: @buyer, fulfillment_slot: slot, submission_key: SecureRandom.uuid,
        summary_digest: "synthetic", summary: { "private" => "SECRET SOURCE" },
        subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      @customer = ProfessionalCustomer.create!(name: "Épicerie été", reference: "=000123", instructions: "SECRET SOURCE")
    end
    sign_in_as(@owner)
    @http_session = Current.session
    @original_adapter = SellerExportRenderJob.queue_adapter
  end

  teardown do
    SellerExportRenderJob.queue_adapter = @original_adapter
    SolidQueue::Job.where(id: @jobs).delete_all if @jobs.any?
    @shops.each do |shop|
      ActsAsTenant.with_tenant(shop) do
        blobs = ActiveStorage::Blob.where(id: SellerExportRenderClaim.pluck(:blob_id).compact).to_a
        [ SellerOrderExport, SellerProfessionalCustomerExport ].each do |model|
          exports = model.all.to_a
          blobs.concat(exports.filter_map { it.file.blob if it.file.attached? })
          ActiveStorage::Attachment.where(record_type: model.name, record_id: exports.map(&:id)).delete_all
          model.delete_all
        end
        blobs.uniq(&:id).each { it.service.delete(it.key); it.delete }
        [ SellerOrderExportEvent, SellerProfessionalCustomerExportEvent, SellerExportRenderClaim,
          SellerExportOutbox, SellerExportRenderAdmission, ProfessionalCustomerEvent, ProfessionalCustomer,
          OrderEvent, Order, FulfillmentSlot, FulfillmentPoint ].each(&:delete_all)
        ShopStaffPermission.where(shop_staff_membership_id: ShopStaffMembership.select(:id)).delete_all
        ShopStaffMembership.delete_all
      end
    end
    Session.where(user_id: @actors.map(&:id)).delete_all
    @shops.each(&:delete)
    @applications.each(&:delete)
    @actors.each(&:delete)
    @settings.each { |key, value| Rails.configuration.x.public_send("#{key}=", value) }
    Current.reset
  end

  %w[orders professional_customers].product(%w[csv pdf]).each do |domain, format|
    test "#{domain} #{format} interface queues then exposes only the published revalidated download" do
      isolated_queue!
      post_request(domain, format)
      assert_response :see_other
      admission = admitted
      assert_redirected_to seller_export_request_path(admission)
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { export_model(domain).count }
      follow_redirect!
      assert_status("waiting")
      assert_select "a[data-export-download]", count: 0
      assert_equal :published, dispatch(admission)
      assert_equal :duplicate, SellerExportRenderJob.new.perform(admission.id, admission.fencing_token)
      get seller_export_request_path(admission)
      assert_status("ready")
      export = ActsAsTenant.with_tenant(@shop) { export_model(domain).sole }
      assert_select "a[data-export-download][href=?]", download_path(domain, export)
      get download_path(domain, export)
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_equal "nosniff", response.headers["X-Content-Type-Options"]
      assert_match(/attachment/, response.headers["Content-Disposition"])
      expected = domain == "orders" ? [
        @order.id.to_s, @order.created_at.in_time_zone("Europe/Paris").iso8601, "En attente de validation"
      ] : [ @customer.id.to_s, @customer.name, @customer.reference, @customer.created_at.in_time_zone("Europe/Paris").iso8601 ]
      if format == "csv"
        expected[1] = "'#{expected[1]}" if domain == "professional_customers"
        expected[2] = "'#{expected[2]}" if domain == "professional_customers"
        assert_equal expected, CSV.parse(response.body, col_sep: ";").last
      else
        assert_equal "application/pdf", response.media_type
        text = PDF::Reader.new(StringIO.new(response.body)).pages.map(&:text).join("\n")
        expected.each { assert_includes text, it }
      end
      assert_not_includes response.body, "SECRET SOURCE"
      assert_not_includes response.body, @buyer.email_address
      travel_to(export.expires_at, with_usec: true) do
        get seller_export_request_path(admission)
        assert_status("failed")
        assert_select "a[data-export-download]", count: 0
        get download_path(domain, export)
        assert_response :not_found
      end
    end
  end

  test "each disabled async guard preserves synchronous create and download" do
    %w[orders professional_customers].product([ [ false, true ], [ true, false ], [ false, false ] ]).each do |domain, (admission, worker)|
      Rails.configuration.x.seller_export_async_admission_enabled = admission
      Rails.configuration.x.seller_export_async_worker_enabled = worker
      post_request(domain)
      assert_response :success
      assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerExportRenderAdmission.count }
      export = ActsAsTenant.with_tenant(@shop) { export_model(domain).order(:id).last! }
      get download_path(domain, export)
      assert_response :success
      get seller_export_request_path(1)
      assert_response :not_found
    end
  end

  test "same shop saturation is explicit and never renders synchronously or creates another outbox" do
    post_request("orders")
    assert_response :see_other
    post_request("professional_customers")
    assert_response :too_many_requests
    assert_equal I18n.t("seller_export_request.saturated"), response.body
    assert_includes response.headers["Cache-Control"], "no-store"
    ActsAsTenant.with_tenant(@shop) do
      assert_equal 1, SellerExportRenderAdmission.count
      assert_equal 1, SellerExportOutbox.count
      assert_equal 0, SellerOrderExport.count
      assert_equal 0, SellerProfessionalCustomerExport.count
    end
  end

  test "two occupied shops explicitly refuse a third shop through the interface" do
    post_request("orders")
    assert_response :see_other
    2.times do |index|
      owner, = new_shop
      sign_in_as(owner)
      @http_session = Current.session
      post_request("professional_customers")
      assert_response(index.zero? ? :see_other : :too_many_requests)
    end
    assert_equal I18n.t("seller_export_request.saturated"), response.body
    assert_not_includes response.body, "SECRET SOURCE"
  end

  test "invalid async input is explicit and assigns no client supplied ownership" do
    post seller_order_exports_path, params: { from: "bad", to: "bad", export_format: "html",
      shop_id: @shop.id, user_id: @buyer.id, role: "owner" }
    assert_response :unprocessable_entity
    assert_equal I18n.t("seller_export_request.invalid"), response.body
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerExportRenderAdmission.count }
    post_request("professional_customers", "csv", user_id: @buyer.id, shop_id: -1, role: "owner")
    assert_response :see_other
    admission = admitted
    assert_equal @owner.id, admission.user_id
    assert_equal @shop.id, admission.shop_id
    assert_equal @http_session.id, admission.captured_session_id
  end

  test "domain and async guards close status and async downloads without exposing staged metadata" do
    isolated_queue!
    post_request("orders")
    admission = admitted
    assert_equal :published, dispatch(admission)
    export = ActsAsTenant.with_tenant(@shop) { SellerOrderExport.sole }
    %i[seller_export_async_admission_enabled seller_export_async_worker_enabled seller_order_export_enabled].each do |key|
      Rails.configuration.x.public_send("#{key}=", false)
      get seller_export_request_path(admission)
      assert_response :not_found
      get seller_order_export_path(export)
      assert_response :not_found
      Rails.configuration.x.public_send("#{key}=", true)
    end
    Rails.configuration.x.seller_professional_customer_export_enabled = false
    post_request("professional_customers")
    assert_response :not_found
  end

  test "another actor tenant or session cannot inspect or download an admission" do
    isolated_queue!
    post_request("orders")
    admission = admitted
    assert_equal :published, dispatch(admission)
    export = ActsAsTenant.with_tenant(@shop) { SellerOrderExport.sole }
    staff = new_user
    ActsAsTenant.with_tenant(@shop) do
      membership = ShopStaffMembership.create!(user: staff, accepted_at: Time.current)
      %w[exports orders].each { grant(membership, it) }
    end
    other_owner, = new_shop
    [ staff, other_owner, @owner ].each do |actor|
      sign_in_as(actor)
      get seller_export_request_path(admission)
      assert_response :not_found
      get seller_order_export_path(export)
      assert_response :not_found
      assert_not_includes response.body, admission.fencing_token
    end
  end

  test "A B A version switch rejects old status download and stale create" do
    isolated_queue!
    post_request("orders")
    admission = admitted
    assert_equal :published, dispatch(admission)
    export = ActsAsTenant.with_tenant(@shop) { SellerOrderExport.sole }
    @http_session.reload
    old_version = @http_session.shop_context_version
    @http_session.update_columns(selected_shop_id: nil, shop_context_version: old_version + 1)
    @http_session.update_columns(selected_shop_id: @shop.id, shop_context_version: old_version + 2)
    get seller_export_request_path(admission)
    assert_response :not_found
    get seller_order_export_path(export)
    assert_response :not_found
    post seller_order_exports_path, params: dates.merge(shop_context_version: old_version)
    assert_response :conflict
  end

  test "logout before serialized execution makes an unusable failed request and never renders" do
    isolated_queue!
    post_request("orders")
    admission = admitted
    @http_session.destroy!
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { dispatch(admission) }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
    sign_in_as(@owner)
    get seller_export_request_path(admission)
    assert_response :not_found
  end

  test "permission withdrawal and regrant during render invalidates status and forbids publication" do
    isolated_queue!
    staff = new_user
    membership = ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.create!(user: staff, accepted_at: Time.current) }
    %w[exports orders].each { grant(membership, it) }
    sign_in_as(staff)
    @http_session = Current.session
    post_request("orders")
    admission = admitted
    original = SellerExportAsyncWorkflow.method(:render)
    shop = @shop
    owner = @owner
    SellerExportAsyncWorkflow.define_singleton_method(:render) do |current, snapshot|
      ActsAsTenant.with_tenant(shop) do
        membership.permissions.find_by!(permission: "orders").destroy!
        membership.permissions.create!(permission: "orders", granted_by: owner, granted_at: Time.current)
      end
      original.call(current, snapshot)
    end
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { dispatch(admission) }
    get seller_export_request_path(admission)
    assert_response :not_found
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerOrderExport.count }
  ensure
    SellerExportAsyncWorkflow.define_singleton_method(:render, original) if original
    SellerExportAsyncWorkflow.singleton_class.send(:private, :render)
  end

  test "journal failure exposes only generic failed status and never the staged private file" do
    isolated_queue!
    post_request("professional_customers", "pdf")
    admission = admitted
    original = SellerProfessionalCustomerExportEvent.method(:create!)
    SellerProfessionalCustomerExportEvent.define_singleton_method(:create!) { |**| raise IOError, "SECRET JOURNAL" }
    assert_raises(SellerExportAsyncWorkflow::Unavailable) { dispatch(admission) }
    get seller_export_request_path(admission)
    assert_status("failed")
    assert_select "a[data-export-download]", count: 0
    claim = ActsAsTenant.with_tenant(@shop) { SellerExportRenderClaim.sole }
    assert claim.blob.service.exist?(claim.staged_blob_key)
    [ claim.staged_blob_key, claim.owner_token, admission.fencing_token, "SECRET", "IOError" ].each {
      assert_not_includes response.body, it
    }
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerProfessionalCustomerExport.count }
    get seller_professional_customer_export_path(claim.blob_id)
    assert_response :not_found
  ensure
    SellerProfessionalCustomerExportEvent.define_singleton_method(:create!, original) if original
  end

  test "professional source edit after ready still refuses the existing download" do
    isolated_queue!
    post_request("professional_customers")
    admission = admitted
    assert_equal :published, dispatch(admission)
    export = ActsAsTenant.with_tenant(@shop) { SellerProfessionalCustomerExport.sole }
    ActsAsTenant.with_tenant(@shop) { @customer.update!(reference: "changed") }
    get seller_professional_customer_export_path(export)
    assert_response :unprocessable_entity
    assert_not_includes response.body, "changed"
  end

  private
    def new_user(seller: false)
      user = User.create!(email_address: "export-http-#{SecureRandom.hex(12)}@example.test",
        password: "password", email_verified_at: Time.current, seller: seller)
      @actors << user
      user
    end

    def new_shop
      owner = new_user(seller: true)
      application = SellerApplication.create!(user: owner, status: "accepted")
      shop = Shop.create!(user: owner, seller_application: application, name: "Boutique synthétique")
      @applications << application
      @shops << shop
      [ owner, shop ]
    end

    def grant(membership, permission)
      ActsAsTenant.with_tenant(@shop) do
        membership.permissions.create!(permission: permission, granted_by: @owner, granted_at: Time.current)
      end
    end

    def dates
      first, last = SellerOrderExportWorkflow.default_dates
      { from: first.iso8601, to: last.iso8601 }
    end

    def post_request(domain, format = "csv", **extra)
      attributes = (domain == "orders" ? dates : {}).merge(export_format: format,
        shop_context_version: @http_session.reload.shop_context_version).merge(extra)
      post(domain == "orders" ? seller_order_exports_path : seller_professional_customer_exports_path, params: attributes)
    end

    def admitted
      ActsAsTenant.without_tenant { SellerExportRenderAdmission.where(user_id: @http_session.user_id).order(:id).last! }
    end

    def isolated_queue!
      skip "Requires a separately configured isolated synthetic queue database" unless
        ActiveRecord::Base.configurations.configs_for(env_name: Rails.env, name: "queue")
      SellerExportRenderJob.queue_adapter = :solid_queue
      assert_not_equal ApplicationRecord.connection_db_config.database, SolidQueue::Record.connection_db_config.database
    end

    def dispatch(admission)
      SellerExportOutboxRelay.call!
      @jobs = SolidQueue::Job.where(class_name: "SellerExportRenderJob").pluck(:id)
      job = SolidQueue::Job.find(@jobs.last)
      assert_equal [ admission.id, admission.fencing_token ], job.arguments.fetch("arguments")
      ActiveJob::Base.execute(job.arguments)
    end

    def assert_status(state)
      assert_response :success
      assert_includes response.headers["Cache-Control"], "no-store"
      assert_select "[data-export-status=?]", state
      assert_includes response.body, I18n.t("seller_export_request.states.#{state}")
    end

    def export_model(domain)
      domain == "orders" ? SellerOrderExport : SellerProfessionalCustomerExport
    end

    def download_path(domain, export)
      domain == "orders" ? seller_order_export_path(export) : seller_professional_customer_export_path(export)
    end
end

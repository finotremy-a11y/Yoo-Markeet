unless ENV["RAILS_ENV"] == "test" && ENV["SYNTHETIC_OBJECT_STORAGE_TEST"] == "1" &&
    ENV["DATABASE_URL"] == "postgresql:///object_storage_synthetic_test?host=/var/run/postgresql"
  raise "Requires the isolated synthetic object-storage exercise"
end

require "test_helper"
require "net/http"
require "open3"
require_relative "../test_helpers/shop_media_test_helper"
require_relative "../test_helpers/fake_clamd_helper"

class SyntheticObjectStorageExercise < ActionDispatch::IntegrationTest
  include ShopMediaTestHelper
  include FakeClamdHelper

  # A separate Rails process must see the committed upload and scan result.
  self.use_transactional_tests = false
  self.fixture_table_names = []
  parallelize(workers: 1)

  setup do
    Current.reset
    raise "Wrong database" unless ActiveRecord::Base.connection.select_value("SELECT current_database()") == "object_storage_synthetic_test"
    raise "Wrong mail transport" unless ActionMailer::Base.delivery_method == :test
    raise "Mail outbox enabled" if AccountMailOutbox.enabled?
    %i[seller_export_async_admission_enabled seller_export_async_worker_enabled
      seller_indicator_export_enabled private_export_cleanup_enabled account_mail_outbox_enabled].each do |guard|
      raise "Feature guard enabled: #{guard}" if Rails.configuration.x.public_send(guard)
    end

    @service = ActiveStorage::Blob.service
    assert_equal "synthetic_object_test", @service.name.to_s
    assert_not @service.public?
    @owner = User.create!(email_address: "storage-#{SecureRandom.hex(12)}@example.test",
      password: "password", email_verified_at: Time.current)
    @shop = create_media_shop(@owner)
    sign_in_as(@owner)
  end

  teardown do
    Current.reset
    [ @shop, @other_shop ].compact.each do |shop|
      shop.user.sessions.destroy_all
      ActsAsTenant.with_tenant(shop) do
        shop.shop_media.each do |media|
          blob = media.blob
          media.destroy!
          blob&.purge
        end
        application = shop.seller_application
        owner = shop.user
        # Retention callbacks intentionally prevent ordinary shop deletion.
        shop.delete
        application.delete
        owner.destroy!
      end
    end
  end

  test "web upload is scanned and read by a separate process without shared local files" do
    media = upload_media
    get seller_shop_medium_path(media)
    assert_response :forbidden
    assert_equal "synthetic_object_test", media.blob.service_name

    Dir.mktmpdir("synthetic-worker-") do |worker_tmp|
      with_clamd_response("stream: OK") do
        output, status = Open3.capture2e(
          { "TMPDIR" => worker_tmp, "ACTIVE_STORAGE_TEST_ROOT" => File.join(worker_tmp, "disk") },
          RbConfig.ruby, "bin/rails", "runner",
          "ScanShopMediaJob.perform_now(#{@shop.id}, #{media.id}); " \
            "blob = ActiveStorage::Blob.find(#{media.blob_id}); " \
            "abort 'byte mismatch' unless Digest::SHA256.hexdigest(blob.download) == '#{Digest::SHA256.hexdigest(PNG)}'"
        )
        assert status.success?, output
      end
      assert_empty Dir.children(worker_tmp)
    end

    ActsAsTenant.with_tenant(@shop) { assert media.reload.clean? }
    get seller_shop_medium_path(media)
    assert_response :success
    assert_equal PNG, response.body.b
    assert_nil response.headers["Location"]
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    uri = URI("http://127.0.0.1:19090/yoomarkeet-synthetic/#{media.blob.key}")
    assert_equal "403", Net::HTTP.get_response(uri).code
  end

  test "another tenant and a revoked seller cannot download or obtain a blob route" do
    media = create_test_media(shop: @shop, status: "clean")
    other_owner = User.create!(email_address: "storage-#{SecureRandom.hex(12)}@example.test",
      password: "password", email_verified_at: Time.current)
    @other_shop = create_media_shop(other_owner)
    sign_in_as(other_owner)
    get seller_shop_medium_path(media)
    assert_response :not_found

    sign_in_as(@owner)
    @owner.update!(seller: false)
    get seller_shop_medium_path(media)
    assert_response :not_found

    [ "/rails/active_storage/blobs/redirect/#{media.blob.signed_id}/image.png",
      "/rails/active_storage/blobs/proxy/#{media.blob.signed_id}/image.png" ].each do |path|
      get path
      assert_response :not_found
      assert_nil response.headers["Location"]
    end
    post "/rails/active_storage/direct_uploads", params: { blob: { filename: "image.png" } }
    assert_response :not_found
  end

  test "a missing object prevents scan completion and raises on download" do
    media = upload_media
    @service.delete(media.blob.key)
    assert_raises(ActiveStorage::FileNotFoundError) { ScanShopMediaJob.new.perform(@shop.id, media.id) }
    assert_pending(media)
    ActsAsTenant.with_tenant(@shop) { media.update!(scan_status: "clean") }
    assert_raises(ActiveStorage::FileNotFoundError) { get seller_shop_medium_path(media) }
  end

  test "corrupted stored bytes cannot pass the scan integrity check" do
    media = upload_media
    @service.upload(media.blob.key, StringIO.new("synthetic corruption"))
    assert_raises(ActiveStorage::IntegrityError) { ScanShopMediaJob.new.perform(@shop.id, media.id) }
    assert_pending(media)
  end

  test "SDK access denial remains explicit and does not publish or fall back to Disk" do
    media = upload_media
    service = build_failure_service(stub_responses: true)
    service.client.client.stub_responses(:head_object, "AccessDenied")
    service.client.client.stub_responses(:get_object, "AccessDenied")
    with_blob_service(service) do
      assert_raises(Aws::S3::Errors::AccessDenied) { ScanShopMediaJob.new.perform(@shop.id, media.id) }
      assert_pending(media)
      ActsAsTenant.with_tenant(@shop) { media.update!(scan_status: "clean") }
      assert_raises(Aws::S3::Errors::AccessDenied) { get seller_shop_medium_path(media) }
    end
  end

  test "an upload denied by the SDK does not create published media or retain its blob" do
    service = build_failure_service(stub_responses: true)
    service.client.client.stub_responses(:put_object, "AccessDenied")
    with_blob_service(service) do
      assert_no_difference [ "ShopMedia.unscoped.count", "ActiveStorage::Blob.count" ] do
        assert_raises(Aws::S3::Errors::AccessDenied) { upload_media }
      end
    end
  end

  test "unreachable local storage remains explicit without publishing the pending file" do
    media = upload_media
    with_blob_service(build_failure_service(endpoint: "http://127.0.0.1:19091")) do
      assert_raises(Seahorse::Client::NetworkingError) { ScanShopMediaJob.new.perform(@shop.id, media.id) }
      assert_pending(media)
      ActsAsTenant.with_tenant(@shop) { media.update!(scan_status: "clean") }
      assert_raises(Seahorse::Client::NetworkingError) { get seller_shop_medium_path(media) }
    end
  end

  test "local technical logs exclude uploaded bytes and object credentials" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.new(ActiveSupport::Logger.new(output, level: :debug))
    components = [ Rails, ActiveRecord::Base, ActionController::Base, ActiveStorage ]
    previous_loggers = components.map(&:logger)
    components.each { |component| component.logger = logger }
    media = upload_media
    with_clamd_response("stream: OK") { ScanShopMediaJob.perform_now(@shop.id, media.id) }
    get seller_shop_medium_path(media)
    assert_response :success
    [ PNG, "synthetic-secret-key", "synthetic-access-key", "X-Amz-Signature", "X-Amz-Credential" ].each do |value|
      assert_not_includes output.string.b, value.b
    end
  ensure
    components&.zip(previous_loggers)&.each { |component, previous| component.logger = previous }
  end

  private
    def upload_media
      upload = Rack::Test::UploadedFile.new(StringIO.new(PNG), "image/png", true, original_filename: "image.png")
      post seller_shop_media_path(format: :json), params: { kind: "shop_photo", file: upload, alt_text: "Image synthétique" }
      assert_response :accepted
      assert_nil response.headers["Location"]
      assert_equal %w[id scan_status], response.parsed_body.keys.sort
      ActsAsTenant.with_tenant(@shop) { ShopMedia.find(response.parsed_body.fetch("id")) }
    end

    def assert_pending(media)
      ActsAsTenant.with_tenant(@shop) { assert_equal "pending", media.reload.scan_status }
      get seller_shop_medium_path(media)
      assert_response :forbidden
    end

    def build_failure_service(**options)
      config = Rails.configuration.active_storage.service_configurations.fetch("synthetic_object_test").symbolize_keys
      ActiveStorage::Service.configure(:failure, failure: config.merge(options))
    end

    def with_blob_service(service)
      previous = ActiveStorage::Blob.services
      previous_default = ActiveStorage::Blob.service
      service.name = "synthetic_object_test"
      ActiveStorage::Blob.services = { "synthetic_object_test" => service }
      ActiveStorage::Blob.service = service
      yield
    ensure
      ActiveStorage::Blob.services = previous
      ActiveStorage::Blob.service = previous_default
    end
end

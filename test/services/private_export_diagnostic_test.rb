require "test_helper"
require "fileutils"
require "stringio"
require "digest"

class PrivateExportDiagnosticTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_setting = Rails.configuration.x.private_export_diagnostic_enabled
    Rails.configuration.x.private_export_diagnostic_enabled = true
    @service = ActiveStorage::Blob.services.fetch(PrivateExportDiagnostic::SERVICE_NAME)
    FileUtils.mkdir_p(@service.root)
    @owner = User.create!(email_address: "diagnostic-#{SecureRandom.hex(10)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Ferme synthétique")
    @exports = []
    @blobs = []
    @attachments = []
    @paths = []
  end

  teardown do
    @attachments.each { it.delete if it.persisted? }
    @blobs.each do |blob|
      ActiveStorage::Attachment.where(blob_id: blob.id).delete_all
      blob.delete
      blob.destroy! if ActiveStorage::Blob.exists?(blob.id)
    end
    @exports.each { |export| ActsAsTenant.with_tenant(@shop) { export.delete } }
    @paths.each { File.unlink(it) if File.exist?(it) || File.symlink?(it) }
    @shop.delete
    @application.delete
    @owner.delete
    Rails.configuration.x.private_export_diagnostic_enabled = @previous_setting
    Current.reset
  end

  test "both domains are attributed through verified references without exposing private values" do
    order = make_export(SellerOrderExport)
    professional = make_export(SellerProfessionalCustomerExport)
    result = PrivateExportDiagnostic.call
    assert_equal "complete", result[:status]
    assert_equal({ "referenced_present" => 2 }, result[:counts])
    assert_equal [ @shop.id ], result[:observations].map { it[:shop_id] }.uniq
    assert_equal %w[orders professional_customers], result[:observations].map { it[:domain] }.sort
    assert result[:observations].all? { it[:attribution] == "verified_reference" }
    [ order, professional ].each { assert_not_includes result.to_json, it.file.blob.key }
    assert_not_includes result.to_json, @owner.email_address
    assert_not_includes result.to_json, "synthetic private payload"
    assert_not_includes result.to_json, "confidential-name.csv"
  end

  test "missing objects unattached blobs and physical orphans have distinct evidence" do
    missing = make_export(SellerOrderExport)
    missing.file.blob.delete
    blob = make_blob
    orphan_key = SecureRandom.base36(28)
    @service.upload(orphan_key, StringIO.new("synthetic orphan"))
    @paths << @service.path_for(orphan_key)
    File.utime(2.hours.ago.to_time, 2.hours.ago.to_time, @paths.last)
    report = PrivateExportDiagnostic.call
    assert_equal "complete", report[:status]
    assert_equal 1, report[:counts]["missing"]
    assert_equal 1, report[:counts]["unattached_blob_candidate"]
    assert_equal 1, report[:counts]["physical_orphan_candidate"]
    report[:observations].reject { it[:classification] == "missing" }.each do |observation|
      assert_nil observation[:shop_id]
      assert_equal "unknown", observation[:attribution]
    end
    assert @service.exist?(blob.key)
    assert File.exist?(@paths.last)
  end

  test "recent objects and unfinalized exports are uncertain at the exact grace threshold" do
    blob = make_blob(created_at: Time.current)
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 1, report[:counts]["transient"]
    time = Time.current
    blob.update_columns(created_at: time - 1.hour)
    travel_to(time, with_usec: true) do
      assert_equal 1, PrivateExportDiagnostic.call[:counts]["unattached_blob_candidate"]
    end
    make_export(SellerOrderExport, ready: false)
    assert_equal "partial", PrivateExportDiagnostic.call[:status]
  end

  test "shared and foreign references never produce tenant attribution" do
    export = make_export(SellerOrderExport)
    @attachments << ActiveStorage::Attachment.create!(record: @owner, name: "synthetic_shared", blob: export.file.blob)
    foreign = make_blob
    @attachments << ActiveStorage::Attachment.create!(record: @owner, name: "synthetic_foreign", blob: foreign)
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 1, report[:counts]["ambiguous"]
    assert_equal 1, report[:counts]["foreign_reference"]
    assert report[:observations].all? { it[:shop_id].nil? }
  end

  test "a tracked staged key is never reported as an orphan, even without blob metadata" do
    blob = make_blob
    token = SecureRandom.uuid
    now = Time.current
    ActsAsTenant.without_tenant do
      admission_id = SellerExportRenderAdmission.insert_all!([ {
        shop_id: @shop.id, user_id: @owner.id, captured_session_id: 1, shop_context_version: 1,
        domain: "professional_customers", format: "csv", fencing_token: token,
        released_at: now, created_at: now, updated_at: now
      } ]).rows.first.first
      @diagnostic_admission_id = admission_id
      SellerExportRenderClaim.insert_all!([ {
        shop_id: @shop.id, seller_export_render_admission_id: admission_id, owner_token: SecureRandom.uuid,
        fencing_token: token, blob_id: blob.id, staged_blob_key: blob.key, created_at: now, updated_at: now
      } ])
    end
    @attachments << ActiveStorage::Attachment.create!(record: @owner, name: "synthetic_shared", blob: blob)
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal({ "tracked_claim" => 1 }, report[:counts])
    assert_nil report[:observations].first[:shop_id]
    assert_not_includes report.to_json, blob.key

    @attachments.pop.delete
    ActiveStorage::Blob.where(id: blob.id).delete_all
    @blobs.delete(blob)
    @paths << @service.path_for(blob.key)
    File.utime(2.hours.ago.to_time, 2.hours.ago.to_time, @paths.last)
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal({ "tracked_claim" => 1 }, report[:counts])
    assert File.exist?(@paths.last)
  ensure
    if @diagnostic_admission_id
      ActsAsTenant.without_tenant do
        SellerExportRenderClaim.where(seller_export_render_admission_id: @diagnostic_admission_id).delete_all
        SellerExportRenderAdmission.where(id: @diagnostic_admission_id).delete_all
      end
    end
  end

  test "general storage referenced files are excluded without being probed or enumerated" do
    export = make_export(SellerOrderExport, service: :test)
    general = ActiveStorage::Blob.service
    names = %i[exist? download open delete]
    originals = names.to_h { [ it, general.method(it) ] }
    names.each { |method| general.define_singleton_method(method) { |*| raise "General storage was accessed" } }
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal({ "out_of_scope" => 1 }, report[:counts])
    assert_includes report[:exclusions], "unreferenced_legacy_objects"
    assert_not_includes report.to_json, export.file.blob.key
  ensure
    originals&.each { |method, original| general.define_singleton_method(method, original) }
  end

  test "zero mutation covers database rows bytes and no upload delete or CSV download" do
    make_export(SellerOrderExport)
    make_export(SellerProfessionalCustomerExport)
    make_blob
    models = [ SellerOrderExport, SellerProfessionalCustomerExport, ActiveStorage::Blob, ActiveStorage::Attachment,
      SellerOrderExportEvent, SellerProfessionalCustomerExportEvent, PrivateExportCleanupState ]
    before_rows = models.map { |model| ActsAsTenant.without_tenant { model.order(:id).map(&:attributes) } }
    before_files = @blobs.to_h do |blob|
      path = blob.service.path_for(blob.key)
      [ path, [ File.size(path), File.mtime(path), Digest::SHA256.file(path).hexdigest ] ]
    end
    calls = []
    methods = %i[upload delete delete_prefixed download open]
    originals = methods.to_h { [ it, @service.method(it) ] }
    methods.each { |method| @service.define_singleton_method(method) { |*| raise "Mutation or content read: #{method}" } }
    subscription = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
      calls << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE|TRUNCATE|ALTER|CREATE|DROP)\b/i)
    end
    assert_equal "complete", PrivateExportDiagnostic.call[:status]
    assert_empty calls
    assert_equal before_rows, models.map { |model| ActsAsTenant.without_tenant { model.order(:id).map(&:attributes) } }
    assert_equal before_files, before_files.to_h do |path, _|
      [ path, [ File.size(path), File.mtime(path), Digest::SHA256.file(path).hexdigest ] ]
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscription) if subscription
    originals&.each { |method, original| @service.define_singleton_method(method, original) }
  end

  test "two shops keep separate verified attribution and a misleading attachment loses it" do
    first = make_export(SellerOrderExport)
    other_owner = User.create!(email_address: "other-diagnostic-#{SecureRandom.hex(10)}@example.com",
      password: "password", email_verified_at: Time.current, seller: true)
    other_application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: other_application, name: "Autre ferme")
    blob = make_blob
    second = ActsAsTenant.with_tenant(other_shop) do
      SellerProfessionalCustomerExport.create!(shop: other_shop, user: other_owner, source_count: 0,
        shop_context_version: 0, expires_at: 24.hours.from_now, ready_at: 2.hours.ago).tap { it.file.attach(blob) }
    end
    report = PrivateExportDiagnostic.call
    assert_equal [ @shop.id, other_shop.id ].sort, report[:observations].map { it[:shop_id] }.sort
    misleading = ActiveStorage::Attachment.create!(record: second, name: "synthetic_shared", blob: first.file.blob)
    @attachments << misleading
    report = PrivateExportDiagnostic.call
    assert_equal 1, report[:counts]["ambiguous"]
    assert report[:observations].find { it[:classification] == "ambiguous" }[:shop_id].nil?
  ensure
    @attachments.delete(misleading)&.delete if misleading
    if second
      ActiveStorage::Attachment.where(record: second).delete_all
      ActsAsTenant.with_tenant(other_shop) { second.delete }
    end
    other_shop&.delete
    other_application&.delete
    other_owner&.delete
  end

  test "closed guard refuses both class and instance entry points before inspecting storage" do
    [ false, nil ].each do |setting|
      Rails.configuration.x.private_export_diagnostic_enabled = setting
      assert_raises(PrivateExportDiagnostic::Disabled) { PrivateExportDiagnostic.call }
      assert_raises(PrivateExportDiagnostic::Disabled) { PrivateExportDiagnostic.new.call }
    end
  end

  test "production is refused even when the diagnostic setting is true" do
    original = Rails.method(:env)
    Rails.define_singleton_method(:env) { ActiveSupport::StringInquirer.new("production") }
    assert_raises(PrivateExportDiagnostic::Disabled) { PrivateExportDiagnostic.call }
    assert_raises(PrivateExportDiagnostic::Disabled) { PrivateExportDiagnostic.new.call }
  ensure
    Rails.define_singleton_method(:env, original) if original
  end

  test "unsafe roots symlinks and overlap with general storage are refused" do
    original_root = @service.root
    previous_env = ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"]
    @service.root = ActiveStorage::Blob.service.root
    ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"] = @service.root.to_s
    assert_raises(PrivateExportDiagnostic::InvalidScope) { PrivateExportDiagnostic.call }
    @service.root = original_root
    ENV.delete("EXPORT_DIAGNOSTIC_TEST_ROOT")
    assert_raises(PrivateExportDiagnostic::InvalidScope) { PrivateExportDiagnostic.call }
  ensure
    @service.root = original_root
    ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"] = previous_env
  end

  test "a symlink root cannot inventory its target" do
    original_root = @service.root
    original_env = ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"]
    link = "#{original_root}-symlink"
    File.symlink(original_root, link)
    @service.root = link
    ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"] = link
    assert_raises(PrivateExportDiagnostic::InvalidScope) { PrivateExportDiagnostic.call }
  ensure
    @service.root = original_root
    ENV["EXPORT_DIAGNOSTIC_TEST_ROOT"] = original_env
    File.unlink(link) if link && File.symlink?(link)
  end

  test "symlinks and foreign file shapes are reported without following them" do
    target = @service.path_for(SecureRandom.base36(28))
    FileUtils.mkdir_p(File.dirname(target))
    File.symlink(ActiveStorage::Blob.service.root, File.join(@service.root, "zz"))
    @paths << File.join(@service.root, "zz")
    File.write(File.join(@service.root, "not-an-export.txt"), "synthetic unrelated")
    @paths << File.join(@service.root, "not-an-export.txt")
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 2, report[:counts]["unknown"]
    assert report[:errors].all? { it[:code] == "unsafe_entry" }
    assert File.symlink?(@paths.first)
  end

  test "per-object access and timeout errors continue but cannot claim complete inventory" do
    broken = make_export(SellerOrderExport).file.blob
    make_export(SellerProfessionalCustomerExport)
    original = PrivateExportDiskInventory.instance_method(:stat)
    [ Errno::EACCES, Timeout::Error ].each do |error_class|
      PrivateExportDiskInventory.define_method(:stat) do |key|
        raise error_class, "synthetic confidential path" if key == broken.key

        original.bind_call(self, key)
      end
      report = PrivateExportDiagnostic.call
      assert_equal "partial", report[:status]
      assert_equal 1, report[:counts]["unknown"]
      assert_equal 1, report[:counts]["referenced_present"]
      assert_equal error_class == Errno::EACCES ? "access_denied" : "timeout", report[:errors].first[:code]
      assert_not_includes report.to_json, "confidential"
      PrivateExportDiskInventory.define_method(:stat, original)
    end
  ensure
    PrivateExportDiskInventory.define_method(:stat, original) if original
  end

  test "reported errors contain neither object keys nor original storage paths" do
    export = make_export(SellerOrderExport)
    key = export.file.blob.key
    original_stat = PrivateExportDiskInventory.instance_method(:stat)
    original_report = Rails.error.method(:report)
    captured = []
    PrivateExportDiskInventory.define_method(:stat) { |*| raise Errno::EACCES, "/private/#{key}/secret.csv" }
    Rails.error.define_singleton_method(:report) { |error, **options| captured << [ error.message, options ] }
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 1, captured.size
    assert_not_includes captured.to_json, key
    assert_not_includes captured.to_json, "/private"
    assert_not_includes report.to_json, "secret.csv"
  ensure
    PrivateExportDiskInventory.define_method(:stat, original_stat) if original_stat
    Rails.error.define_singleton_method(:report, original_report) if original_report
  end

  test "SQL debug logging does not expose diagnostic object keys" do
    export = make_export(SellerOrderExport)
    original = ActiveRecord::Base.logger
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    logger.level = Logger::DEBUG
    ActiveRecord::Base.logger = logger
    assert_equal "complete", PrivateExportDiagnostic.call[:status]
    assert_not_includes output.string, export.file.blob.key
    assert_not_includes output.string, "SELECT"
  ensure
    ActiveRecord::Base.logger = original
  end

  test "global interrupted inventory is failed with observations preserved" do
    make_export(SellerOrderExport)
    original = PrivateExportDiskInventory.instance_method(:each_entry)
    PrivateExportDiskInventory.define_method(:each_entry) { |**| raise IOError, "synthetic inventory unavailable" }
    report = PrivateExportDiagnostic.call
    assert_equal "failed", report[:status]
    assert_equal 1, report[:counts]["referenced_present"]
    assert_equal "storage_unavailable", report[:errors].last[:code]
  ensure
    PrivateExportDiskInventory.define_method(:each_entry, original) if original
  end

  test "disappearance during two observations is changed rather than absent or healthy" do
    export = make_export(SellerOrderExport)
    key = export.file.blob.key
    original = PrivateExportDiskInventory.instance_method(:stat)
    calls = 0
    PrivateExportDiskInventory.define_method(:stat) do |candidate|
      calls += 1 if candidate == key
      next nil if candidate == key && calls > 1

      original.bind_call(self, candidate)
    end
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal({ "changed" => 1 }, report[:counts])
    assert export.file.blob.service.exist?(key)
  ensure
    PrivateExportDiskInventory.define_method(:stat, original) if original
  end

  test "a concurrent cleanup changing references is observed as changed" do
    export = make_export(SellerOrderExport)
    key = export.file.blob.key
    original = PrivateExportDiskInventory.instance_method(:stat)
    original_attribution = export.updated_at
    calls = 0
    PrivateExportDiskInventory.define_method(:stat) do |candidate|
      result = original.bind_call(self, candidate)
      if candidate == key && (calls += 1) == 1
        ActsAsTenant.with_tenant(export.shop) { export.update_columns(updated_at: original_attribution + 1.second) }
      end
      result
    end
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 1, report[:counts]["changed"]
    assert_nil report[:observations].first[:shop_id]
  ensure
    PrivateExportDiskInventory.define_method(:stat, original) if original
  end

  test "upload size mismatch is incomplete and does not read or repair bytes" do
    export = make_export(SellerOrderExport)
    path = @service.path_for(export.file.blob.key)
    File.write(path, "partial")
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 1, report[:counts]["incomplete_upload"]
    assert_equal "partial", File.read(path)
  end

  test "budgets stop reports explicitly including directory-only traversal" do
    3.times { make_blob }
    with_constant(:MAX_OBSERVATIONS, 2) do
      report = PrivateExportDiagnostic.call
      assert_equal "partial", report[:status]
      assert_equal 2, report[:observations].size
      assert_includes report[:limits_reached], "observations"
    end
    with_constant(:MAX_ENTRIES, 1) do
      report = PrivateExportDiagnostic.call
      assert_equal "partial", report[:status]
      assert_equal 1, report[:storage_entries_examined]
      assert_includes report[:limits_reached], "storage_entries"
    end
    with_constant(:MAX_SECONDS, 0) do
      report = PrivateExportDiagnostic.call
      assert_equal "partial", report[:status]
      assert_includes report[:limits_reached], "duration"
    end
  end

  test "database pagination crosses 500 records without claiming missing files are orphans" do
    ids = ActsAsTenant.with_tenant(@shop) do
      SellerOrderExport.insert_all!(Array.new(501) do
        { shop_id: @shop.id, user_id: @owner.id, shop_context_version: 0, source_count: 0,
          created_at: 2.hours.ago, updated_at: 2.hours.ago, ready_at: 2.hours.ago, expires_at: 1.day.from_now }
      end, returning: %w[id]).rows.flatten
    end
    report = PrivateExportDiagnostic.call
    assert_equal "partial", report[:status]
    assert_equal 501, report[:counts]["missing_attachment"]
    assert_equal 501, report[:observations].map { it[:id] }.uniq.size
    assert_empty report[:limits_reached]
  ensure
    ActsAsTenant.with_tenant(@shop) { SellerOrderExport.where(id: ids).delete_all } if ids
  end

  private
    def make_blob(created_at: 2.hours.ago, service: PrivateExportDiagnostic::SERVICE_NAME)
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("synthetic private payload"),
        filename: "confidential-name.csv", content_type: "text/csv", identify: false,
        metadata: { analyzed: true }, service_name: service)
      blob.update_columns(created_at: created_at)
      @blobs << blob
      blob
    end

    def make_export(model, ready: true, service: PrivateExportDiagnostic::SERVICE_NAME)
      blob = make_blob(service: service)
      export = ActsAsTenant.with_tenant(@shop) do
        model.create!(shop: @shop, user: @owner, shop_context_version: 0,
          source_count: 0, expires_at: 24.hours.from_now, ready_at: ready ? 2.hours.ago : nil)
          .tap { it.file.attach(blob) }
      end
      export.update_columns(created_at: 2.hours.ago)
      @exports << export
      export
    end

    def with_constant(name, value)
      original = PrivateExportDiagnostic.const_get(name)
      PrivateExportDiagnostic.send(:remove_const, name)
      PrivateExportDiagnostic.const_set(name, value)
      yield
    ensure
      PrivateExportDiagnostic.send(:remove_const, name)
      PrivateExportDiagnostic.const_set(name, original)
    end
end

require "test_helper"
require "timeout"
require "csv"
require "zip"

class SellerIndicatorExportConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @previous_setting = Rails.configuration.x.seller_indicator_export_enabled
    Rails.configuration.x.seller_indicator_export_enabled = true
    suffix = SecureRandom.hex(10)
    @owner = User.create!(email_address: "ind-lock-owner-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @staff = User.create!(email_address: "ind-lock-staff-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Synthetic")
    @owner_session = @owner.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    @staff_session = @staff.sessions.create!(selected_shop_id: @shop.id, shop_context_version: 1)
    ActsAsTenant.with_tenant(@shop) do
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      %w[exports orders messaging].each do |permission|
        @membership.permissions.create!(permission:, granted_by: @owner, granted_at: Time.current)
      end
    end
    Current.session = @staff_session
    @conversation = Conversation.create!(scope_kind: "shop", shop: @shop, created_by: @owner, subject: "Synthetic")
    @message = @conversation.messages.create!(author: @owner, body: "Synthetic private message",
      idempotency_key: SecureRandom.uuid, published_at: Time.current)
    MessageNotification.create!(message: @message, recipient: @staff)
  end

  teardown do
    Rails.configuration.x.seller_indicator_export_enabled = @previous_setting
    Current.reset
    if @admin
      events = CommunicationModerationEvent.where(actor_id: @admin.id, message_id: @message&.id)
      PersonalNotification.where(moderation_event_id: events.select(:id)).delete_all
      ModerationNotice.where(communication_moderation_event_id: events.select(:id)).delete_all
      events.delete_all
      PlatformAdminAccessLog.where(actor_id: @admin.id, subject_type: "Message", subject_id: @message&.id.to_s).delete_all
      @admin.sessions.delete_all
      @admin.webauthn_credentials.delete_all
      @admin.mfa_recovery_codes.delete_all
      @admin.delete
    end
    MessageNotification.where(message_id: @message&.id).delete_all
    Message.where(id: @message&.id).delete_all
    Conversation.where(id: @conversation&.id).delete_all
    ActsAsTenant.with_tenant(@shop) do
      SellerIndicatorExportEvent.delete_all
      ShopStaffEvent.delete_all
      ShopStaffPermission.delete_all
      ShopStaffMembership.delete_all
    end
    Session.where(user_id: [ @owner.id, @staff.id ]).delete_all
    @shop.delete
    @application.delete
    @owner.delete
    @staff.delete
  end

  test "export waiting for committed withdrawal cannot use old permissions" do
    started = Queue.new
    export_thread = nil
    Current.session = @owner_session
    User.transaction do
      @owner.lock!("FOR NO KEY UPDATE")
      @owner_session.lock!
      @shop.lock!
      withdraw_messaging
      export_thread = export_worker(started)
      wait_for_blocking(started)
    end
    values = csv_values(Timeout.timeout(20) { export_thread.value })
    assert_equal [ "Nouvelles commandes", "Commandes en préparation", "Commandes prêtes" ], values.keys
    assert_equal %w[0 0 0], values.values
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.uncached { SellerIndicatorExportEvent.count } }
  ensure
    export_thread&.join(20)
  end

  test "withdrawal waits for journal commit and next export revalidates" do
    at_journal = Queue.new
    release = Queue.new
    exporter_started = Queue.new
    revoker_started = Queue.new
    export_thread = revoker_thread = nil
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*args|
      payload = args.last
      next unless Thread.current[:indicator_export_test]

      sql = payload[:sql].to_s
      statements << sql if sql.include?("statement_timestamp()")
      if sql.match?(/INSERT INTO "seller_indicator_export_events"/)
        at_journal << true
        release.pop
      end
    end
    export_thread = export_worker(exporter_started, instrument: true)
    Timeout.timeout(10) { exporter_started.pop }
    Timeout.timeout(10) { at_journal.pop }
    revoker_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        Current.session = Session.find(@owner_session.id)
        revoker_started << connection.select_value("SELECT pg_backend_pid()")
        withdraw_orders
      ensure
        Current.reset
      end
    end
    wait_for_blocking(revoker_started)
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
    release << true
    first = csv_values(Timeout.timeout(20) { export_thread.value })
    Timeout.timeout(20) { revoker_thread.value }
    assert_includes first.keys, "Commandes prêtes"
    assert_equal "1", first.fetch("Notifications de message non lues")
    assert_equal 1, statements.size
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.uncached { SellerIndicatorExportEvent.count } }
    started = Queue.new
    next_export = export_worker(started)
    Timeout.timeout(10) { started.pop }
    assert_equal({ "Notifications de message non lues" => "1" },
      csv_values(Timeout.timeout(20) { next_export.value }))
  ensure
    release << true if release
    export_thread&.join(20)
    revoker_thread&.join(20)
    next_export&.join(20)
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  test "an existing repeatable read transaction is refused" do
    Current.session = @staff_session
    User.transaction(isolation: :repeatable_read) do
      assert_raises(ActiveRecord::TransactionIsolationError) do
        SellerIndicatorExport.call(shop: @shop, actor: @staff)
      end
    end
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
  end

  test "export waiting for a committed message hide excludes the hidden notification" do
    setup_moderator
    started = Queue.new
    export_thread = nil
    Current.session = @admin_session
    CommunicationModerationEvent.transaction do
      hide_message
      export_thread = export_worker(started)
      wait_for_blocking(started)
    end
    values = csv_values(Timeout.timeout(20) { export_thread.value })
    assert_equal "hidden", @message.reload.status
    assert_equal "0", values.fetch("Notifications de message non lues")
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.uncached { SellerIndicatorExportEvent.count } }
  ensure
    export_thread&.join(20)
  end

  test "message hide waits for export journal and a later export excludes it" do
    setup_moderator
    at_journal = Queue.new
    release = Queue.new
    exporter_started = Queue.new
    moderator_started = Queue.new
    export_thread = moderator_thread = next_export = nil
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*args|
      next unless Thread.current[:indicator_export_test]
      next unless args.last[:sql].to_s.match?(/INSERT INTO "seller_indicator_export_events"/)

      at_journal << true
      release.pop
    end
    export_thread = export_worker(exporter_started, instrument: true)
    Timeout.timeout(10) { exporter_started.pop }
    Timeout.timeout(10) { at_journal.pop }
    moderator_thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        Current.session = Session.find(@admin_session.id)
        moderator_started << connection.select_value("SELECT pg_backend_pid()")
        hide_message
      ensure
        Current.reset
      end
    end
    wait_for_blocking(moderator_started)
    assert_equal "published", @message.reload.status
    release << true
    first = csv_values(Timeout.timeout(20) { export_thread.value })
    Timeout.timeout(20) { moderator_thread.value }
    assert_equal "1", first.fetch("Notifications de message non lues")
    assert_equal "hidden", @message.reload.status
    started = Queue.new
    next_export = export_worker(started)
    Timeout.timeout(10) { started.pop }
    assert_equal "0", csv_values(Timeout.timeout(20) { next_export.value }).fetch("Notifications de message non lues")
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.uncached { SellerIndicatorExportEvent.count } }
  ensure
    release << true if release
    export_thread&.join(20)
    moderator_thread&.join(20)
    next_export&.join(20)
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  private
    def setup_moderator
      @admin = User.create!(email_address: "ind-moderator-#{SecureRandom.hex(10)}@example.com",
        password: "password", email_verified_at: Time.current)
      @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Synthetic key")
      MfaRecoveryCode.generate_for!(user: @admin)
      PlatformAdminPromotion.call(user: @admin)
      @admin_session = @admin.sessions.create!(mfa_verified_at: Time.current)
    end

    def hide_message
      CommunicationModeration.decide!(actor: User.find(@admin.id), target: Message.find(@message.id),
        action: "hide_message", reason: "Synthetic moderation", access_reason: "Synthetic test")
    end

    def withdraw_orders
      ShopStaffWorkflow.new(actor: User.find(@owner.id), shop: Shop.find(@shop.id))
        .update_permissions!(@membership.id, %w[exports messaging])
    end

    def withdraw_messaging
      ShopStaffWorkflow.new(actor: User.find(@owner.id), shop: Shop.find(@shop.id))
        .update_permissions!(@membership.id, %w[exports orders])
    end

    def export_worker(started, instrument: false)
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          Thread.current[:indicator_export_test] = instrument
          Current.session = Session.find(@staff_session.id)
          ActiveRecord::Base.cache do
            actor = User.find(@staff.id)
            shop = Shop.find(@shop.id)
            ShopAccess.for(user: actor, shop:)
            started << connection.select_value("SELECT pg_backend_pid()")
            SellerIndicatorExport.call(shop:, actor:)
          end
        ensure
          Current.reset
        end
      end
    end

    def wait_for_blocking(queue)
      pid = Timeout.timeout(10) { queue.pop }
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT cardinality(pg_blocking_pids(?))", pid ])
      ActiveRecord::Base.uncached do
        Timeout.timeout(10) { sleep 0.02 until ActiveRecord::Base.connection.select_value(sql).to_i.positive? }
      end
    end

    def csv_values(archive)
      values = nil
      Zip::File.open_buffer(archive) do |zip|
        csv = zip.get_entry("indicateurs.csv").get_input_stream.read.force_encoding("UTF-8")
        values = CSV.parse(csv, col_sep: ";").drop(2).to_h
      end
      values
    end
end

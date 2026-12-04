require "test_helper"
require "csv"
require "zip"
require "pdf/reader"

class Seller::IndicatorExportsControllerTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @previous_setting = Rails.configuration.x.seller_indicator_export_enabled
    Rails.configuration.x.seller_indicator_export_enabled = true
    suffix = SecureRandom.hex(10)
    @owner = User.create!(email_address: "ind-owner-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @staff = User.create!(email_address: "ind-staff-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current)
    @other = User.create!(email_address: "ind-other-#{suffix}@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    @application = SellerApplication.create!(user: @owner, status: "accepted")
    @other_application = SellerApplication.create!(user: @other, status: "accepted")
    @shop = Shop.create!(user: @owner, seller_application: @application, name: "Secret boutique")
    @other_shop = Shop.create!(user: @other, seller_application: @other_application, name: "Autre boutique")
    @membership = ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.create!(user: @staff, accepted_at: Time.current) }
  end

  teardown do
    Rails.configuration.x.seller_indicator_export_enabled = @previous_setting
    Current.reset
    ActsAsTenant.without_tenant do
      SellerIndicatorExportEvent.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      conversation_ids = Conversation.where(shop_id: [ @shop&.id, @other_shop&.id ]).select(:id)
      message_ids = Message.where(conversation_id: conversation_ids).select(:id)
      MessageNotification.where(message_id: message_ids).delete_all
      ConversationParticipant.where(conversation_id: conversation_ids).delete_all
      Message.where(conversation_id: conversation_ids).delete_all
      Conversation.where(id: conversation_ids).delete_all
      ShopStaffEvent.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      ShopStaffPermission.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      ShopStaffMembership.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      GroupRequest.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      InvoiceDraft.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      ProductInventory.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      Product.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      ProfessionalCustomerEvent.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      ProfessionalCustomer.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      Order.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      FulfillmentSlot.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
      FulfillmentPoint.where(shop_id: [ @shop&.id, @other_shop&.id ]).delete_all
    end
    Session.where(user_id: [ @owner&.id, @staff&.id, @other&.id ]).delete_all
    Shop.where(id: [ @shop&.id, @other_shop&.id ]).delete_all
    SellerApplication.where(id: [ @application&.id, @other_application&.id ]).delete_all
    User.where(id: [ @owner&.id, @staff&.id, @other&.id ]).delete_all
  end

  test "archive has identical dated values in both formats and is recalculated without stored objects" do
    grant("exports", "orders", "professional_customers")
    create_order(@shop, "submitted")
    create_order(@shop, "preparing")
    create_order(@shop, "ready")
    create_order(@shop, "delivered")
    create_order(@other_shop, "ready")
    ActsAsTenant.with_tenant(@shop) do
      ProfessionalCustomer.create!(name: "Secret client")
      ProfessionalCustomer.create!(name: "Archived", archived_at: Time.current)
    end
    ActsAsTenant.with_tenant(@other_shop) { ProfessionalCustomer.create!(name: "Other secret") }
    sign_in_as(@staff)
    blobs_before = ActiveStorage::Blob.count
    attachments_before = ActiveStorage::Attachment.count
    uploads = []
    subscriber = ActiveSupport::Notifications.subscribe("service_upload.active_storage") { |*args| uploads << args.last }
    begin
      post seller_indicator_export_path
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end
    assert_response :success
    assert_equal "application/zip", response.media_type
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_equal "nosniff", response.headers["X-Content-Type-Options"]
    csv, text = archive_content
    rows = CSV.parse(csv, col_sep: ";")
    timestamp = rows.first.last
    assert_includes text, timestamp
    values = rows.drop(2).to_h
    assert_equal "1", values.fetch("Nouvelles commandes")
    assert_equal "1", values.fetch("Commandes en préparation")
    assert_equal "1", values.fetch("Commandes prêtes")
    assert_equal "1", values.fetch("Fiches professionnelles non archivées")
    assert_equal 4, values.size
    values.each { |label, value| assert_includes text, "#{label} : #{value}" }
    [ csv, text ].each do |content|
      assert_no_match(/Secret boutique|Secret client|Other secret|Autre boutique/, content)
    end
    assert_equal blobs_before, ActiveStorage::Blob.count
    assert_equal attachments_before, ActiveStorage::Attachment.count
    assert_empty uploads
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }

    create_order(@shop, "ready")
    post seller_indicator_export_path
    assert_response :success
    assert_equal "2", CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h.fetch("Commandes prêtes")
    assert_equal 2, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
  end

  test "flag, rights, zero counts, withdrawal and closed shop" do
    grant("exports")
    sign_in_as(@staff)
    get seller_dashboard_path
    assert_select "form[action=?][data-turbo=false]", seller_indicator_export_path, count: 1
    post seller_indicator_export_path
    assert_response :unprocessable_entity
    assert_includes response.body, I18n.t("seller_indicator_export.empty")
    grant("orders")
    post seller_indicator_export_path
    assert_response :success
    assert_equal %w[0 0 0], CSV.parse(archive_content.first, col_sep: ";").drop(2).map(&:last)
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.where(permission: "exports").delete_all }
    post seller_indicator_export_path
    assert_response :not_found
    sign_in_as(@owner)
    @shop.update!(closed_at: Time.current)
    post seller_indicator_export_path
    assert_response :success
    labels = CSV.parse(archive_content.first, col_sep: ";").drop(2).map(&:first)
    assert_includes labels, "Commandes prêtes"
    assert_not_includes labels, "Fiches professionnelles non archivées"
    assert_not_includes labels, "Produits en rupture"
    Rails.configuration.x.seller_indicator_export_enabled = false
    post seller_indicator_export_path
    assert_response :not_found
    get seller_dashboard_path
    assert_select "form[action=?]", seller_indicator_export_path, count: 0
  end

  test "failed journal prevents delivery" do
    sign_in_as(@owner)
    original = SellerIndicatorExportEvent.method(:create!)
    reports = []
    subscriber = Object.new
    subscriber.define_singleton_method(:report) { |error, **options| reports << [ error, options ] }
    Rails.error.subscribe(subscriber)
    logger = Rails.logger
    original_log_error = logger.method(:error)
    logged = []
    logger.define_singleton_method(:error) { |message = nil, &block| logged << (message || block&.call) }
    SellerIndicatorExportEvent.define_singleton_method(:create!) do |**attributes|
      original.call(**attributes)
      raise ActiveRecord::RecordInvalid
    end
    post seller_indicator_export_path
    assert_response :service_unavailable
    assert_not_equal "application/zip", response.media_type
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
    assert_equal 1, reports.size
    error, options = reports.first
    assert_instance_of SellerIndicatorExport::JournalFailure, error
    assert_instance_of ActiveRecord::RecordInvalid, error.cause
    assert_equal true, options[:handled]
    assert_equal({ export_domain: "indicators", operation: "journal" }, options[:context].slice(:export_domain, :operation))
    assert_includes logged, "Indicator export journal failed: ActiveRecord::RecordInvalid"
  ensure
    Rails.error.unsubscribe(subscriber) if subscriber
    logger.define_singleton_method(:error, original_log_error) if original_log_error
    SellerIndicatorExportEvent.define_singleton_method(:create!, original) if original
  end

  test "messaging count uses personal readable unread shop notifications only" do
    grant("exports", "messaging")
    sign_in_as(@staff)
    conversation = Conversation.create!(scope_kind: "shop", shop: @shop, created_by: @owner, subject: "Synthetic")
    message = conversation.messages.create!(author: @owner, body: "Confidentiel",
      idempotency_key: SecureRandom.uuid, published_at: Time.current)
    notification = MessageNotification.create!(message:, recipient: @staff)
    assert_equal "delivered", notification.reload.app_status
    read_message = conversation.messages.create!(author: @owner, body: "Lu",
      idempotency_key: SecureRandom.uuid, published_at: Time.current)
    read_notice = MessageNotification.create!(message: read_message, recipient: @staff)
    PersonalNotification.find_by!(message_notification: read_notice).mark_read!
    other_conversation = Conversation.create!(scope_kind: "shop", shop: @other_shop, created_by: @other, subject: "Autre")
    other_conversation.conversation_participants.create!(user: @staff, joined_at: Time.current)
    other_message = other_conversation.messages.create!(author: @other, body: "Autre message",
      idempotency_key: SecureRandom.uuid, published_at: Time.current)
    other_notice = MessageNotification.create!(message: other_message, recipient: @staff)
    assert_equal "delivered", other_notice.reload.app_status
    post seller_indicator_export_path
    assert_response :success
    assert_equal "1", CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h.fetch("Notifications de message non lues")
    message.update!(status: "hidden")
    post seller_indicator_export_path
    assert_response :success
    assert_equal "0", CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h.fetch("Notifications de message non lues")
    assert_not_includes archive_content.last, "Confidentiel"
  end

  test "owner counts stock, pending groups and preparing drafts as on the dashboard" do
    ActsAsTenant.with_tenant(@shop) do
      [ [ 0, 3 ], [ 2, 3 ], [ 5, 3 ] ].each do |quantity, threshold|
        product = Product.create!(name: "Private product")
        ProductInventory.create!(product:, on_hand_quantity: quantity, reserved_quantity: 0,
          allocated_quantity: 0, low_stock_threshold: threshold)
      end
      GroupRequest.create!(requested_by: @staff, representative_name: "Privé",
        representative_role: "Responsable", group_name: "Confidentiel")
      InvoiceDraft.create!(month: Date.current.beginning_of_month, preparation_key: SecureRandom.uuid)
      draft = InvoiceDraft.create!(month: Date.current.beginning_of_month, preparation_key: SecureRandom.uuid)
      InvoiceDraft.where(id: draft.id).update_all(status: "generated", version_count: 1)
    end
    ActsAsTenant.with_tenant(@other_shop) do
      product = Product.create!(name: "Other product")
      ProductInventory.create!(product:, on_hand_quantity: 0, reserved_quantity: 0, allocated_quantity: 0)
      InvoiceDraft.create!(month: Date.current.beginning_of_month, preparation_key: SecureRandom.uuid)
    end
    sign_in_as(@owner)
    get seller_dashboard_path
    assert_response :success
    assert_select "[data-dashboard-section=stock]", text: /1 produit en rupture/
    assert_select "[data-dashboard-section=stock]", text: /1 produit en stock faible/
    assert_select "[data-dashboard-section=group_requests]", text: /1 demande en attente/
    assert_select "[data-dashboard-section=invoice_drafts]", text: /1 brouillon en préparation/
    post seller_indicator_export_path
    assert_response :success
    values = CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h
    assert_equal "1", values.fetch("Produits en rupture")
    assert_equal "1", values.fetch("Produits en stock faible, hors rupture")
    assert_equal "1", values.fetch("Demandes de groupe en attente")
    assert_equal "1", values.fetch("Brouillons en préparation")
    assert_equal 9, values.size
    assert_not_includes archive_content.last, "Confidentiel"
  end

  test "expired sessions and stale shop context cannot export" do
    grant("exports", "orders")
    sign_in_as(@staff)
    post seller_indicator_export_path
    assert_response :success
    Current.session.update!(shop_context_version: 2)
    post seller_indicator_export_path, params: { shop_context_version: 1 }
    assert_response :conflict
    Current.session.update!(created_at: 31.days.ago)
    post seller_indicator_export_path, params: { shop_context_version: 2 }
    assert_redirected_to new_session_path
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
  end

  test "a session expiring during generation cannot receive an archive" do
    sign_in_as(@owner)
    original = SellerIndicatorExport.method(:render_archive)
    test_case = self
    SellerIndicatorExport.define_singleton_method(:render_archive) do |snapshot|
      result = original.call(snapshot)
      test_case.travel_to(31.days.from_now)
      result
    end
    post seller_indicator_export_path
    assert_response :forbidden
    assert_not_equal "application/zip", response.media_type
    assert_equal 0, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
  ensure
    travel_back
    if original
      SellerIndicatorExport.define_singleton_method(:render_archive, original)
      SellerIndicatorExport.private_class_method(:render_archive)
    end
  end

  test "stock and invoice indicators obey separate rights and invoice prerequisites" do
    grant("exports", "stock", "professional_customers", "invoice_drafts")
    sign_in_as(@staff)
    post seller_indicator_export_path
    assert_response :success
    values = CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h
    assert_equal [ "Produits en rupture", "Produits en stock faible, hors rupture",
      "Fiches professionnelles non archivées", "Brouillons en préparation" ], values.keys
    ActsAsTenant.with_tenant(@shop) { @membership.permissions.where(permission: "professional_customers").delete_all }
    post seller_indicator_export_path
    assert_response :success
    values = CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h
    assert_equal [ "Produits en rupture", "Produits en stock faible, hors rupture" ], values.keys
  end

  test "switching shops never combines collaborator permissions" do
    grant("exports", "orders")
    ActsAsTenant.with_tenant(@other_shop) do
      membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      %w[exports stock].each do |permission|
        membership.permissions.create!(permission:, granted_by: @other, granted_at: Time.current)
      end
    end
    sign_in_as(@staff)
    Current.session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    post seller_indicator_export_path
    assert_response :success
    assert_includes CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h.keys, "Commandes prêtes"
    patch shop_selection_path, params: { shop_selection: { shop_id: @other_shop.id, version: 1 } }
    assert_response :see_other
    post seller_indicator_export_path, params: { shop_context_version: 2 }
    assert_response :success
    values = CSV.parse(archive_content.first, col_sep: ";").drop(2).to_h
    assert_equal [ "Produits en rupture", "Produits en stock faible, hors rupture" ], values.keys
    assert_equal 1, ActsAsTenant.with_tenant(@shop) { SellerIndicatorExportEvent.count }
    assert_equal 1, ActsAsTenant.with_tenant(@other_shop) { SellerIndicatorExportEvent.count }
  end

  private
    def grant(*keys)
      ActsAsTenant.with_tenant(@shop) do
        keys.each { |key| @membership.permissions.create!(permission: key, granted_by: @owner, granted_at: Time.current) }
      end
    end

    def create_order(shop, status)
      ActsAsTenant.with_tenant(shop) do
        point = FulfillmentPoint.create!(name: "Point", mode: "pickup", location: "Adresse fictive")
        slot = point.fulfillment_slots.create!(shop:, starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour, closes_at: 1.day.from_now, capacity: 10)
        Order.create!(user: @staff, fulfillment_slot: slot, status:, submission_key: SecureRandom.uuid,
          fulfillment_confirmation_required: status == "submitted",
          summary_digest: "synthetic", summary: { "test" => "synthetic" }, subtotal_cents: 0, fee_cents: 0, total_cents: 0)
      end
    end

    def archive_content
      files = {}
      Zip::File.open_buffer(response.body) do |zip|
        assert_equal %w[indicateurs.csv indicateurs.pdf], zip.entries.map(&:name)
        zip.each { |entry| files[entry.name] = entry.get_input_stream.read }
      end
      [ files.fetch("indicateurs.csv").force_encoding("UTF-8"),
        PDF::Reader.new(StringIO.new(files.fetch("indicateurs.pdf"))).pages.map(&:text).join("\n") ]
    end
end

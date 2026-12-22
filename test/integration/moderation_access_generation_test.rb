require "test_helper"

class ModerationAccessGenerationTest < ActionDispatch::IntegrationTest
  ACCESS_PATHS = {
    conversations: [ :access_conversations_path, :conversations_path ],
    products: [ :access_queue_admin_products_path, :admin_products_path ],
    product_reports: [ :access_queue_admin_product_reports_path, :admin_product_reports_path ],
    moderation_reviews: [ :access_queue_admin_moderation_reviews_path, :admin_moderation_reviews_path ],
    communication_moderation: [
      :access_admin_communication_moderation_events_path, :admin_communication_moderation_events_path
    ],
    communication_deliveries: [ :access_admin_communication_deliveries_path, :admin_communication_deliveries_path ]
  }.freeze

  setup do
    @realtime_flags = {
      admin_support_realtime_enabled: Rails.configuration.x.admin_support_realtime_enabled,
      shop_conversation_cable_enabled: Rails.configuration.x.shop_conversation_cable_enabled
    }
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Key")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)

    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Generation test shop")
    @product = ActsAsTenant.with_tenant(@shop) do
      Product.create!(name: "Generation test product", published: true)
    end
    @conversation = Conversation.create!(scope_kind: "support", subject: "Private generation test", created_by: seller)
    @message = @conversation.messages.create!(author: seller, body: "Private generation test message",
      idempotency_key: "generation-test", published_at: Time.current)

    sign_in_as(@admin)
    @admin_session = Current.session
    @admin_session.update!(mfa_verified_at: Time.current)
  end

  teardown do
    @realtime_flags.each { |name, value| Rails.configuration.x.public_send("#{name}=", value) }
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  ACCESS_PATHS.each do |source, (access_path, redirect_path)|
    test "#{source} rotates access even after realtime is disabled" do
      configure_realtime(admin_realtime: true, shop_realtime: true)
      grant_access(access_path, redirect_path, reason: "Initial investigation")
      previous_cookie = cookies[session_cookie_key]
      assert_authorized_reads(reason: "Initial investigation")

      grant_access(access_path, redirect_path, reason: "Renewed investigation")
      renewed_cookie = cookies[session_cookie_key]
      assert_denied_access(previous_cookie)

      configure_realtime(admin_realtime: false, shop_realtime: false)
      assert_denied_access(previous_cookie)

      cookies[session_cookie_key] = renewed_cookie
      assert_authorized_reads(reason: "Renewed investigation")
    end
  end

  [ 0, 1 ].each do |generation|
    test "legacy cookie without generation is refused at generation #{generation}" do
      configure_realtime(admin_realtime: false, shop_realtime: false)
      if generation.zero?
        get conversations_path
        assert_response :success
      else
        grant_access(:access_conversations_path, :conversations_path, reason: "Current investigation")
      end
      assert_equal generation, @admin_session.reload.admin_moderation_generation

      legacy_access = {
        "reason" => "Legacy investigation",
        "expires_at" => 10.minutes.from_now.to_i,
        "session_id" => @admin_session.id
      }
      payload = request.session.to_hash.merge("moderation_admin_access" => legacy_access)
      cookie_jar = ActionDispatch::TestRequest.create.cookie_jar
      cookie_jar.signed_or_encrypted[session_cookie_key] = payload

      assert_denied_access(cookie_jar[session_cookie_key])
      assert_equal generation, @admin_session.reload.admin_moderation_generation

      grant_access(:access_conversations_path, :conversations_path, reason: "Replacement investigation")
      assert_authorized_reads(reason: "Replacement investigation")
    end
  end

  private
    def configure_realtime(admin_realtime:, shop_realtime:)
      Rails.configuration.x.admin_support_realtime_enabled = admin_realtime
      Rails.configuration.x.shop_conversation_cable_enabled = shop_realtime
    end

    def session_cookie_key
      Rails.application.config.session_options.fetch(:key)
    end

    def grant_access(access_path, redirect_path, reason:)
      assert_difference -> { @admin_session.reload.admin_moderation_generation }, 1 do
        post public_send(access_path), params: { access_reason: reason }
      end
      assert_redirected_to public_send(redirect_path)
      assert_nil flash[:alert]
      access = request.session.fetch(:moderation_admin_access)
      assert_equal reason, access.fetch("reason")
      assert_equal @admin_session.id, access.fetch("session_id")
      assert_equal @admin_session.admin_moderation_generation, access.fetch("generation")
      assert_operator access.fetch("expires_at"), :>, Time.current.to_i
      assert_predicate cookies[session_cookie_key], :present?
    end

    def assert_authorized_reads(reason:)
      [ [ conversation_path(@conversation), @conversation, @message.body ],
        [ admin_product_path(@product), @product, @product.name ] ].each do |path, subject, content|
        assert_difference "PlatformAdminAccessLog.count", 1 do
          get path
          assert_response :success
        end
        assert_includes response.body, content
        assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: subject.class.name,
          subject_id: subject.id.to_s, reason:)
      end
    end

    def assert_denied_access(cookie)
      assert_predicate cookie, :present?
      cookies[session_cookie_key] = cookie
      assert_no_difference "PlatformAdminAccessLog.count" do
        get conversation_path(@conversation)
        assert_response :forbidden
        assert_not_includes response.body, @message.body

        get admin_product_path(@product)
        assert_redirected_to admin_products_path
        assert_not_includes response.body, @product.name
      end
      assert_no_difference [ "PlatformAdminAccessLog.count", "CommunicationModerationEvent.count" ] do
        post admin_communication_moderation_events_path, params: {
          target_type: "message", target_id: @message.id,
          moderation_action: "hide_message", reason: "Attempt with obsolete access"
        }
        assert_response :forbidden
      end
      assert_equal "published", @message.reload.status
    end
end

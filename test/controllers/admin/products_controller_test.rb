require "test_helper"

class Admin::ProductsControllerTest < ActionDispatch::IntegrationTest
  setup do
    seller = users(:one)
    application = SellerApplication.create!(user: seller, status: "accepted")
    seller.update!(seller: true)
    @shop = Shop.create!(user: seller, seller_application: application, name: "Ferme")
    @product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Tomates", published: true) }
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_queue_admin_products_path, params: { access_reason: "Modération de la fiche" }
  end

  teardown do
    Current.reset
  end

  test "an administrator records a suspension and notifies the seller" do
    get admin_products_path
    assert_response :success
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "Product", subject_id: @product.id.to_s, reason: "Modération de la fiche")
    get admin_product_path(@product)
    assert_response :success
    assert_enqueued_jobs 1, only: ModerationNotificationJob do
      post moderate_admin_product_path(@product), params: { moderation: {
        measure: "suspended", category: "prohibited_or_risky", reason: "Risque identifié", corrections: "Préciser l'origine"
      } }
    end
    assert_redirected_to admin_product_path(@product)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal "suspended", @product.reload.moderation_status
      event = @product.moderation_events.last
      mail = ProductModerationMailer.decision(event.id)
      assert_equal [ @shop.user.email_address ], mail.to
      assert_includes mail.body.encoded, "Risque identifié"
      assert_includes mail.body.encoded, "Préciser l'origine"
    end
  end

  test "incomplete decisions are rejected without notification or state change" do
    assert_no_enqueued_jobs only: ModerationNotificationJob do
      post moderate_admin_product_path(@product), params: { moderation: { measure: "suspended" } }
    end
    assert_redirected_to admin_product_path(@product)
    assert_equal I18n.t("flash.product_moderation.invalid"), flash[:alert]
    ActsAsTenant.with_tenant(@shop) { assert_equal "none", @product.reload.moderation_status }
  end

  test "a seller and an administrator without MFA cannot moderate" do
    Current.session.update!(mfa_verified_at: nil)
    get admin_products_path
    assert_redirected_to new_session_path
    sign_out
    sign_in_as(users(:one))
    post moderate_admin_product_path(@product), params: { moderation: {
      measure: "suspended", category: "legal_or_platform_rules", reason: "Motif", corrections: "Correction"
    } }
    assert_response :forbidden
    ActsAsTenant.with_tenant(@shop) { assert_equal "none", @product.reload.moderation_status }
  end

  test "administrative access expires and hides private products until a reason is provided" do
    travel 11.minutes
    get admin_products_path
    assert_response :success
    assert_no_match "Tomates", response.body
    post moderate_admin_product_path(@product), params: { moderation: {
      measure: "suspended", category: "legal_or_platform_rules", reason: "Motif", corrections: "Correction"
    } }
    assert_response :forbidden
  end

  test "moderation history is paginated" do
    ActsAsTenant.with_tenant(@shop) do
      21.times do |index|
        @product.moderate!(actor: @admin, measure: "correction_requested", category: "incomplete_or_misleading",
          reason: "Motif #{index}", corrections: "Correction")
      end
    end

    get admin_product_path(@product)
    assert_response :success
    assert_select "article", count: 20
    assert_select "nav[aria-label='Pagination']"

    get admin_product_path(@product), params: { page: 2 }
    assert_response :success
    assert_select "article", count: 1
    assert_includes response.body, "Motif 0"
  end
end

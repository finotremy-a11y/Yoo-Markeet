require "test_helper"

class ProductModerationTest < ActiveSupport::TestCase
  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    Current.session = @admin.sessions.create!(mfa_verified_at: Time.current)
  end

  teardown do
    Current.reset
  end

  test "a verified administrator records a motivated suspension without deleting the product" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Tomates", published: true)
      event = product.moderate!(actor: @admin, measure: "suspended", category: "prohibited_or_risky",
        reason: "Risque identifié", corrections: "Préciser les informations")
      assert_equal "suspended", product.reload.moderation_status
      assert product.published?
      assert_equal @admin, event.actor
      assert_equal @shop, event.shop
      assert_equal "Risque identifié", event.reason
      assert_equal "Préciser les informations", event.corrections
      assert_raises(ActiveRecord::RecordInvalid) do
        product.moderate!(actor: @admin, measure: "correction_requested", category: "incomplete_or_misleading",
          reason: "Correction", corrections: "Compléter")
      end
      assert_equal "suspended", product.reload.moderation_status
      product.update!(name: "Tomates corrigées", published: false)
      assert_not product.update(published: true)
    end
  end

  test "moderation requires a valid category, reasons and an administrator MFA session" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Tomates", published: true)
      assert_raises(ActiveRecord::RecordInvalid) do
        product.moderate!(actor: @admin, measure: "suspended", category: "other", reason: "", corrections: "")
      end
      assert_equal "none", product.reload.moderation_status
      assert_empty product.moderation_events
      Current.session.update!(mfa_verified_at: nil)
      assert_raises(Pundit::NotAuthorizedError) do
        product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules", reason: "Motif", corrections: "Correction")
      end
      assert_raises(Pundit::NotAuthorizedError) do
        product.moderate!(actor: @seller, measure: "suspended", category: "legal_or_platform_rules", reason: "Motif", corrections: "Correction")
      end
    end
  end
end

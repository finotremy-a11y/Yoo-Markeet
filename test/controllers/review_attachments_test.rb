require "test_helper"
require_relative "../test_helpers/fake_clamd_helper"

class ReviewAttachmentsTest < ActionDispatch::IntegrationTest
  include FakeClamdHelper

  setup do
    @seller = users(:one)
    application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    @shop = Shop.create!(user: @seller, seller_application: application, name: "Ferme")
    @admin = users(:two)
    @admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    @product = ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", published: true)
      product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules",
        reason: "Informations manquantes", corrections: "Compléter")
      product
    end
    sign_out
    sign_in_as(@seller)
    post seller_product_moderation_review_path(@product), params: { statement: "Dossier corrigé" }
    @review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.last }
  end

  teardown { Current.reset }

  test "attachments stay private until scanned and pending scans block decisions" do
    upload = Rack::Test::UploadedFile.new(StringIO.new("%PDF-1.4\npreuve"), "application/pdf", true, original_filename: "preuve.pdf")
    post seller_moderation_review_review_attachments_path(@review), params: { file: upload }
    assert_redirected_to seller_moderation_review_path(@review)
    attachment = ActsAsTenant.with_tenant(@shop) { ProductReviewAttachment.last }
    get product_review_attachment_path(attachment)
    assert_response :forbidden

    sign_out
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_queue_admin_moderation_reviews_path, params: { access_reason: "Examen du dossier" }
    post acknowledge_admin_moderation_review_path(@review)
    post decide_admin_moderation_review_path(@review), params: { outcome: "lift", reason: "Conforme" }
    assert_equal I18n.t("flash.reviews.invalid"), flash[:alert]
    assert_equal "suspended", ActsAsTenant.with_tenant(@shop) { @product.reload.moderation_status }

    with_clamd_response("stream: OK") { ScanProductReviewAttachmentJob.perform_now(@shop.id, attachment.id) }
    get product_review_attachment_path(attachment)
    assert_response :success
    assert_equal "%PDF-1.4\npreuve", response.body
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "ProductReviewAttachment", subject_id: attachment.id.to_s)

    sign_out
    outsider = User.create!(email_address: "outsider@example.com", password: "password", password_confirmation: "password", email_verified_at: Time.current)
    sign_in_as(outsider)
    get product_review_attachment_path(attachment)
    assert_response :not_found
  end

  test "infected attachments are purged and cannot be downloaded" do
    upload = Rack::Test::UploadedFile.new(StringIO.new("%PDF-1.4\npreuve"), "application/pdf", true, original_filename: "preuve.pdf")
    post seller_moderation_review_review_attachments_path(@review), params: { file: upload }
    attachment = ActsAsTenant.with_tenant(@shop) { ProductReviewAttachment.last }
    blob = attachment.blob
    with_clamd_response("stream: Eicar-Signature FOUND") { ScanProductReviewAttachmentJob.perform_now(@shop.id, attachment.id) }
    ActsAsTenant.with_tenant(@shop) { assert_equal "rejected", attachment.reload.scan_status }
    assert_not ActiveStorage::Blob.exists?(blob.id)
    assert_not blob.service.exist?(blob.key)
    get product_review_attachment_path(attachment)
    assert_response :forbidden
  end
end

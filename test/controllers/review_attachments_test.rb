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

  test "catalog staff can upload and download a clean attachment until catalog permission is withdrawn" do
    staff = User.create!(email_address: "review-catalog-staff@example.com", password: "password",
      email_verified_at: Time.current)
    membership = add_staff(staff, %w[catalog stock])
    sign_in_as(staff)
    get seller_moderation_review_path(@review)
    assert_response :success

    assert_difference "ActiveStorage::Blob.count", 1 do
      post seller_moderation_review_review_attachments_path(@review), params: { file: pdf_upload }
    end
    assert_redirected_to seller_moderation_review_path(@review)
    attachment = ActsAsTenant.with_tenant(@shop) { @review.attachments.sole }
    assert_equal "pending", attachment.scan_status
    assert_no_business_writes_or_scans do
      get product_review_attachment_path(attachment)
      assert_response :forbidden
    end
    with_clamd_response("stream: OK") { ScanProductReviewAttachmentJob.perform_now(@shop.id, attachment.id) }
    get product_review_attachment_path(attachment)
    assert_response :success
    assert_equal "%PDF-1.4\npreuve", response.body

    staff_session = Current.session
    Current.session = @seller.sessions.create!
    ShopStaffWorkflow.new(actor: @seller, shop: @shop).update_permissions!(membership.id, %w[stock])
    Current.session = staff_session
    assert_equal %w[stock], ActsAsTenant.with_tenant(@shop) { membership.reload.permission_keys }
    original_review = @review.reload.attributes
    original_attachment = attachment.reload.attributes
    original_blob = attachment.blob.attributes

    assert_no_business_writes_or_scans do
      post seller_moderation_review_review_attachments_path(@review), params: { file: pdf_upload }
      assert_response :not_found
      get product_review_attachment_path(attachment)
      assert_response :not_found
    end
    assert_equal original_review, @review.reload.attributes
    assert_equal original_attachment, attachment.reload.attributes
    assert_equal original_blob, attachment.blob.reload.attributes
    assert_equal "%PDF-1.4\npreuve", attachment.blob.download
  end

  test "catalog staff cannot upload or download another shop's review attachment" do
    other_seller = User.create!(email_address: "review-other-seller@example.com", password: "password",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_seller, status: "accepted")
    other_shop = Shop.create!(user: other_seller, seller_application: application, name: "Autre ferme")
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    other_product = ActsAsTenant.with_tenant(other_shop) do
      Product.create!(name: "Poire", published: true).tap do |product|
        product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules",
          reason: "Informations manquantes", corrections: "Compléter")
      end
    end
    sign_in_as(other_seller)
    post seller_product_moderation_review_path(other_product), params: { statement: "Dossier corrigé" }
    other_review = ActsAsTenant.with_tenant(other_shop) { ProductModerationReview.sole }
    assert_redirected_to seller_moderation_review_path(other_review)
    post seller_moderation_review_review_attachments_path(other_review), params: { file: pdf_upload }
    assert_redirected_to seller_moderation_review_path(other_review)
    other_attachment = ActsAsTenant.with_tenant(other_shop) { other_review.attachments.sole }
    with_clamd_response("stream: OK") { ScanProductReviewAttachmentJob.perform_now(other_shop.id, other_attachment.id) }
    get product_review_attachment_path(other_attachment)
    assert_response :success
    assert_equal "%PDF-1.4\npreuve", response.body

    staff = User.create!(email_address: "review-other-staff@example.com", password: "password",
      email_verified_at: Time.current)
    add_staff(staff, %w[catalog])
    sign_in_as(staff)
    post seller_moderation_review_review_attachments_path(@review), params: { file: pdf_upload }
    assert_redirected_to seller_moderation_review_path(@review)
    own_attachment = ActsAsTenant.with_tenant(@shop) { @review.attachments.sole }
    with_clamd_response("stream: OK") { ScanProductReviewAttachmentJob.perform_now(@shop.id, own_attachment.id) }
    get product_review_attachment_path(own_attachment)
    assert_response :success
    assert_equal "%PDF-1.4\npreuve", response.body

    original_review = other_review.reload.attributes
    original_attachment = other_attachment.reload.attributes
    original_blob = other_attachment.blob.attributes
    assert_no_business_writes_or_scans do
      post seller_moderation_review_review_attachments_path(other_review), params: { file: pdf_upload }
      assert_response :not_found
      get product_review_attachment_path(other_attachment)
      assert_response :not_found
    end
    assert_equal original_review, other_review.reload.attributes
    assert_equal original_attachment, other_attachment.reload.attributes
    assert_equal original_blob, other_attachment.blob.reload.attributes
    assert_equal "%PDF-1.4\npreuve", other_attachment.blob.download
  end

  private
    def pdf_upload
      Rack::Test::UploadedFile.new(StringIO.new("%PDF-1.4\npreuve"), "application/pdf", true, original_filename: "preuve.pdf")
    end

    def add_staff(user, permissions)
      ActsAsTenant.with_tenant(@shop) do
        ShopStaffMembership.create!(user:, accepted_at: Time.current).tap do |membership|
          permissions.each { membership.permissions.create!(permission: _1, granted_by: @seller, granted_at: Time.current) }
        end
      end
    end

    def assert_no_business_writes_or_scans
      writes = []
      callback = lambda do |*, payload|
        sql = payload[:sql]
        writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i) &&
          !sql.match?(/\A\s*(INSERT INTO|UPDATE|DELETE FROM)\s+"sessions"/i)
      end
      assert_no_enqueued_jobs only: ScanProductReviewAttachmentJob do
        ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      end
      assert_empty writes
    end
end

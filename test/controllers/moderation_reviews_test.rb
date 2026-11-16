require "test_helper"

class ModerationReviewsTest < ActionDispatch::IntegrationTest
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
      product = Product.create!(name: "Tomates", published: true)
      product.moderate!(actor: @admin, measure: "suspended", category: "legal_or_platform_rules",
        reason: "Informations manquantes", corrections: "Compléter")
      product
    end
    sign_out
  end

  teardown { Current.reset }

  test "seller and administrator complete the review without automatic republication" do
    sign_in_as(@seller)
    post seller_product_moderation_review_path(@product), params: { statement: "Informations corrigées" }
    review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.last }
    assert_redirected_to seller_moderation_review_path(review)
    get seller_moderation_review_path(review)
    assert_response :success
    assert_match review.reference, response.body
    get catalog_product_path(@product)
    assert_response :not_found

    sign_out
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_queue_admin_moderation_reviews_path, params: { access_reason: "Examen du dossier" }
    get admin_moderation_reviews_path
    assert_response :success
    get admin_moderation_review_path(review)
    assert_response :success
    assert_emails 1 do
      post acknowledge_admin_moderation_review_path(review)
    end
    assert_redirected_to admin_moderation_review_path(review)
    assert_enqueued_jobs 1, only: ModerationNotificationJob do
      post request_information_admin_moderation_review_path(review), params: { message: "Fournir le détail" }
    end
    assert_equal "waiting_for_information", ActsAsTenant.with_tenant(@shop) { review.reload.status }

    sign_out
    sign_in_as(@seller)
    post provide_information_seller_moderation_review_path(review), params: { message: "Détail fourni" }
    assert_redirected_to seller_moderation_review_path(review)
    get catalog_product_path(@product)
    assert_response :not_found

    sign_out
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_queue_admin_moderation_reviews_path, params: { access_reason: "Décision du dossier" }
    assert_enqueued_jobs 1, only: ModerationNotificationJob do
      post decide_admin_moderation_review_path(review), params: { outcome: "lift", reason: "Fiche conforme" }
    end
    assert_redirected_to admin_moderation_review_path(review)
    assert_equal "decided", ActsAsTenant.with_tenant(@shop) { review.reload.status }
    get catalog_product_path(@product)
    assert_response :success
  end

  test "another seller cannot inspect or change a review" do
    sign_in_as(@seller)
    post seller_product_moderation_review_path(@product), params: { statement: "Corrigé" }
    review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.last }
    sign_out
    other = User.create!(email_address: "other@example.com", password: "password", password_confirmation: "password", email_verified_at: Time.current)
    application = SellerApplication.create!(user: other, status: "accepted")
    other.update!(seller: true)
    Shop.create!(user: other, seller_application: application, name: "Autre")
    sign_in_as(other)
    get seller_moderation_review_path(review)
    assert_response :not_found
    post provide_information_seller_moderation_review_path(review), params: { message: "Intrusion" }
    assert_response :not_found
    get admin_moderation_reviews_path
    assert_response :forbidden
  end

  test "receipt is recorded only after delivery and an open review blocks shop closure" do
    sign_in_as(@seller)
    post seller_product_moderation_review_path(@product), params: { statement: "Dossier corrigé" }
    review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.last }
    ActsAsTenant.with_tenant(@shop) { assert_nil review.reload.acknowledged_at }
    post close_shop_path, params: { current_password: "password" }
    assert_redirected_to shop_path
    assert_equal I18n.t("flash.shops.review_pending"), flash[:alert]
    assert_nil @shop.reload.closed_at

    perform_enqueued_jobs only: ModerationNotificationJob
    ActsAsTenant.with_tenant(@shop) do
      assert review.reload.acknowledged_at
      assert_equal "in_review", review.status
      assert_nil review.events.find_by!(event_type: "acknowledged").actor_id
    end
    assert_equal [ @seller.email_address ], ActionMailer::Base.deliveries.last.to
  end

  test "an extension is mailed before its deadline is updated" do
    sign_in_as(@seller)
    post seller_product_moderation_review_path(@product), params: { statement: "Dossier corrigé" }
    review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.last }
    original_deadline = review.decision_due_on
    deadline = FrenchBusinessDays.add(original_deadline, 2)
    sign_out
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
    post access_queue_admin_moderation_reviews_path, params: { access_reason: "Examen du dossier" }
    assert_emails 1 do
      post extend_deadline_admin_moderation_review_path(review), params: { deadline: deadline.iso8601, message: "Analyse complémentaire" }
    end
    assert_redirected_to admin_moderation_review_path(review)
    ActsAsTenant.with_tenant(@shop) do
      assert_equal deadline, review.reload.decision_due_on
      assert_nil review.acknowledged_at
      assert review.events.exists?(event_type: "deadline_notification_delivered")
    end
    assert_includes ActionMailer::Base.deliveries.last.body.encoded, "Analyse complémentaire"
  end

  test "disabled mail delivery does not record a false receipt" do
    sign_in_as(@seller)
    post seller_product_moderation_review_path(@product), params: { statement: "Dossier corrigé" }
    review = ActsAsTenant.with_tenant(@shop) { ProductModerationReview.last }
    previous = ActionMailer::Base.perform_deliveries
    ActionMailer::Base.perform_deliveries = false
    assert_raises(RuntimeError) { ProductModerationReviewMailer.receipt(review.id).deliver_now }
    ActsAsTenant.with_tenant(@shop) { assert_nil review.reload.acknowledged_at }
  ensure
    ActionMailer::Base.perform_deliveries = previous
  end
end

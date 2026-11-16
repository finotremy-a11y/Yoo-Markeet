require "test_helper"

class Admin::SellerApplicationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: "seller-review-admin", public_key: "public-key", name: "Clé de revue")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)

    applicant = users(:two)
    @application = SellerApplication.create!(user: applicant)
    @application.versions.create!(
      contact_name: "Camille Martin",
      contact_email: applicant.email_address,
      business_name: "Ferme des collines",
      siret: "12345678901234",
      activity_description: "Production maraîchère locale",
      address_line_1: "1 rue des Jardins",
      postal_code: "75001",
      city: "Paris",
      products_description: "Légumes de saison"
    )
    @application.update!(status: "under_review")
  end

  teardown do
    Current.reset
  end

  test "queue requires an access reason and logs each dossier it displays" do
    get admin_seller_applications_path
    assert_response :success

    post access_queue_admin_seller_applications_path, params: { access_reason: "Support request 42" }
    assert_redirected_to admin_seller_applications_path
    get admin_seller_applications_path

    assert_response :success
    assert PlatformAdminAccessLog.exists?(actor: @admin, subject_type: "SellerApplication", subject_id: @application.id.to_s, reason: "Support request 42")
  end

  test "dossier review and decision require a recorded access reason" do
    post accept_admin_seller_application_path(@application)
    assert_response :forbidden
    assert @application.reload.under_review?

    post access_admin_seller_application_path(@application), params: { access_reason: "Support request 42" }
    assert_redirected_to admin_seller_application_path(@application)

    perform_enqueued_jobs do
      post accept_admin_seller_application_path(@application)
    end

    assert_redirected_to admin_seller_application_path(@application)
    assert @application.reload.accepted?
    assert users(:two).reload.seller?
    assert_equal 1, PlatformAdminAccessLog.where(actor: @admin, subject_type: "SellerApplication", subject_id: @application.id.to_s).count
  end

  test "rejection is notified and the applicant corrects and resubmits the preserved dossier" do
    legal_form = SellerApplicationClassification.create!(classification_type: "legal_form", name: "Coopérative")
    activity = SellerApplicationClassification.create!(classification_type: "activity", name: "Agriculture")
    original = @application.current_version
    original.update!(legal_form: legal_form, activity: activity, submitted_at: Time.current)
    applicant = users(:two)
    ActionMailer::Base.deliveries.clear

    post access_admin_seller_application_path(@application), params: { access_reason: "Examen du dossier" }
    perform_enqueued_jobs do
      post reject_admin_seller_application_path(@application), params: { reason: "Préciser les produits" }
    end
    assert @application.reload.rejected?
    mail = ActionMailer::Base.deliveries.last
    assert_equal [ applicant.email_address ], mail.to
    assert_includes mail.body.decoded, "Préciser les produits"
    decision = @application.events.find_by!(event_type: "rejected")
    assert_equal @admin, decision.actor
    assert decision.occurred_at

    sign_out
    sign_in_as(applicant)
    get edit_seller_application_path
    assert_response :success
    patch seller_application_path, params: { seller_application_version: { products_description: "Légumes et fruits de saison" } }
    assert_redirected_to edit_seller_application_path
    perform_enqueued_jobs { post submit_seller_application_path }
    assert_redirected_to seller_application_path
    assert @application.reload.under_review?
    assert_equal "Légumes de saison", original.reload.products_description
    assert_equal "Légumes et fruits de saison", @application.current_version.products_description
    assert_equal "Préciser les produits", decision.reload.reason
    assert_equal applicant, @application.events.find_by!(event_type: "revision_submitted").actor
  end
end

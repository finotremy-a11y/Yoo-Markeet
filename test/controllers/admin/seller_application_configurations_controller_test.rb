require "test_helper"

class Admin::SellerApplicationConfigurationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @admin.webauthn_credentials.create!(credential_id: "seller-config-admin", public_key: "public-key", name: "Clé de configuration")
    MfaRecoveryCode.generate_for!(user: @admin)
    PlatformAdminPromotion.call(user: @admin)
    sign_in_as(@admin)
    Current.session.update!(mfa_verified_at: Time.current)
  end

  teardown do
    Current.reset
  end

  test "platform administrator can configure classifications and document requirements" do
    post admin_seller_application_classifications_path, params: {
      seller_application_classification: { classification_type: "legal_form", name: "Coopérative" }
    }
    assert_redirected_to admin_seller_application_classifications_path
    legal_form = SellerApplicationClassification.find_by!(classification_type: "legal_form", name: "Coopérative")

    post admin_seller_application_classifications_path, params: {
      seller_application_classification: { classification_type: "activity", name: "Apiculture" }
    }
    activity = SellerApplicationClassification.find_by!(classification_type: "activity", name: "Apiculture")

    post admin_seller_document_requirements_path, params: {
      seller_document_requirement: {
        legal_form_id: legal_form.id,
        activity_id: activity.id,
        name: "Attestation de coopérative",
        description: "Attestation justifiant l'activité",
        required: "1"
      }
    }

    assert_redirected_to admin_seller_document_requirements_path
    requirement = SellerDocumentRequirement.find_by!(legal_form: legal_form, activity: activity)
    assert requirement.required?
    assert requirement.active?
  end

  test "ordinary account cannot access document configuration" do
    sign_out
    sign_in_as(users(:two))

    get admin_seller_document_requirements_path

    assert_response :forbidden
  end
end

require "test_helper"

# == Schema Information
#
# Table name: seller_applications
#
#  id         :bigint           not null, primary key
#  status     :string           default("draft"), not null
#  created_at :datetime         not null
#  updated_at :datetime         not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_seller_applications_on_user_id  (user_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class SellerApplicationTest < ActiveSupport::TestCase
  setup do
    @applicant = users(:one)
    @legal_form = SellerApplicationClassification.create!(classification_type: "legal_form", name: "Entreprise individuelle")
    @activity = SellerApplicationClassification.create!(classification_type: "activity", name: "Maraîchage")
    @application = SellerApplication.create!(user: @applicant)
    @version = @application.versions.create!(valid_version_attributes)
  end

  teardown do
    Current.reset
  end

  test "versions are numbered automatically" do
    assert_equal 1, @version.version_number
    assert_equal 2, @application.versions.create!(business_name: "Nouvelle version").version_number
  end

  test "submission waits for required documents and snapshots requirements" do
    requirement = create_requirement(required: true)

    assert_not @application.submit_application!(actor: @applicant)
    assert @application.reload.draft?
    assert_nil @version.reload.submitted_at

    requirement.update!(required: false)
    assert @application.submit_application!(actor: @applicant)

    @application.reload
    @version.reload
    assert @application.under_review?
    assert_not @applicant.reload.seller?
    assert_equal [ { "id" => requirement.id, "name" => requirement.name, "description" => requirement.description, "required" => false } ], @version.document_requirements_snapshot
    assert_equal "submitted", @application.events.last.event_type
  end

  test "unsupported file bytes are rejected even when declared as a PDF" do
    document = @version.documents.build(
      requirement_name: "Justificatif d'activité",
      file: { io: StringIO.new("texte sans signature PDF"), filename: "justificatif.pdf", content_type: "application/pdf" }
    )

    assert_not document.save
    assert document.errors[:file].any?
  end

  test "inactive or wrongly typed classifications prevent submission" do
    @legal_form.update!(active: false)
    assert_not @version.complete_for_submission?
    assert @version.errors[:legal_form].any?

    @legal_form.update!(active: true, classification_type: "activity")
    assert_not @version.complete_for_submission?
    assert @version.errors[:legal_form].any?
  end

  test "requested changes create a preserved version before resubmission" do
    original_business_name = @version.business_name
    assert @application.submit_application!(actor: @applicant)
    admin = promote_admin(users(:two))
    assert @application.request_information!(actor: admin, reason: "Préciser les produits proposés")

    revision = @application.editable_version
    assert_equal 2, revision.version_number
    assert_equal original_business_name, revision.business_name
    revision.update!(business_name: "Nouvelle ferme")

    assert @application.submit_application!(actor: @applicant)
    assert @application.reload.under_review?
    assert_equal original_business_name, @application.versions.first.business_name
    assert_equal "Nouvelle ferme", @application.current_version.business_name
    assert_equal [ "submitted", "information_requested", "revision_submitted" ], @application.events.map(&:event_type)
  end

  test "a rejected application can be corrected and resubmitted with its decision preserved" do
    assert @application.submit_application!(actor: @applicant)
    admin = promote_admin(users(:two))
    assert @application.reject_application!(actor: admin, reason: "Documents incomplets")

    revision = @application.editable_version
    revision.update!(business_name: "Ferme corrigée")
    assert @application.submit_application!(actor: @applicant)

    assert @application.reload.under_review?
    assert_equal "Documents incomplets", @application.events.find_by!(event_type: "rejected").reason
    assert_equal "Ferme corrigée", @application.current_version.business_name
    assert_equal %w[submitted rejected revision_submitted], @application.events.map(&:event_type)
  end

  test "application policy scopes a user to their own dossier" do
    other = SellerApplication.create!(user: users(:two))
    visible = SellerApplicationPolicy::Scope.new(@applicant, SellerApplication).resolve

    assert_includes visible, @application
    assert_not_includes visible, other
  end

  test "acceptance activates seller status only after a distinct administrator decision" do
    assert @application.submit_application!(actor: @applicant)
    assert @application.under_review?
    assert_not @applicant.reload.seller?

    admin = promote_admin(users(:two))
    assert @application.accept_application!(actor: admin)

    @application.reload
    assert @application.accepted?
    assert @applicant.reload.seller?
    assert_equal "accepted", @application.events.last.event_type
  end

  test "an administrator cannot approve their own seller application" do
    admin = promote_admin(@applicant)
    @application.update!(status: "under_review")

    assert_raises(Pundit::NotAuthorizedError) do
      @application.accept_application!(actor: admin)
    end
    assert_not @applicant.reload.seller?
  end

  test "acceptance cannot bypass required clean documents" do
    create_requirement(required: true)
    @application.update!(status: "under_review")
    admin = promote_admin(users(:two))

    assert_not @application.accept_application!(actor: admin)
    assert @application.reload.under_review?
    assert_not @applicant.reload.seller?
  end

  test "review decisions require the administrator's verified MFA session" do
    assert @application.submit_application!(actor: @applicant)
    admin = promote_admin(users(:two), mfa_verified: false)

    assert_raises(Pundit::NotAuthorizedError) do
      @application.accept_application!(actor: admin)
    end
    assert @application.reload.under_review?
  end

  test "rejection requires a reason and records the administrator decision" do
    assert @application.submit_application!(actor: @applicant)
    admin = promote_admin(users(:two))

    assert_not @application.reject_application!(actor: admin, reason: "  ")
    assert @application.reload.under_review?
    assert @application.reject_application!(actor: admin, reason: "Documents incomplets")

    event = @application.events.last
    assert @application.reload.rejected?
    assert_equal "Documents incomplets", event.reason
    assert_not @applicant.reload.seller?
  end

  private
    def valid_version_attributes
      {
        legal_form: @legal_form,
        activity: @activity,
        contact_name: "Camille Martin",
        contact_email: @applicant.email_address,
        business_name: "Ferme des collines",
        siret: "12345678901234",
        activity_description: "Production maraîchère locale",
        address_line_1: "1 rue des Jardins",
        postal_code: "75001",
        city: "Paris",
        products_description: "Légumes de saison"
      }
    end

    def create_requirement(required:)
      SellerDocumentRequirement.create!(
        legal_form: @legal_form,
        activity: @activity,
        name: "Justificatif d'activité",
        description: "Document justificatif",
        required: required
      )
    end

    def promote_admin(user, mfa_verified: true)
      user.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "public-key", name: "Clé de test")
      MfaRecoveryCode.generate_for!(user: user)
      PlatformAdminPromotion.call(user: user)
      Current.session = user.sessions.create!(mfa_verified_at: mfa_verified ? Time.current : nil)
      user
    end
end

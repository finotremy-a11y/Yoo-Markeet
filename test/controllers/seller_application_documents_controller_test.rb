require "test_helper"
require "rack/test"
require "tempfile"

class SellerApplicationDocumentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @legal_form = SellerApplicationClassification.create!(classification_type: "legal_form", name: "Entreprise individuelle")
    @activity = SellerApplicationClassification.create!(classification_type: "activity", name: "Maraîchage")
    @application = SellerApplication.create!(user: @user)
    @version = @application.versions.create!(legal_form: @legal_form, activity: @activity)
    @requirement = SellerDocumentRequirement.create!(
      legal_form: @legal_form,
      activity: @activity,
      name: "Justificatif d'activité",
      description: "Document justificatif"
    )
  end

  teardown do
    Current.reset
  end

  test "uploaded documents stay private until scanned clean" do
    with_uploaded_pdf("justificatif.pdf", "%PDF-1.4\ncontenu de test") do |file|
      post seller_application_documents_path, params: {
        seller_document_requirement_id: @requirement.id,
        file: file
      }
    end

    assert_response :redirect
    assert_enqueued_jobs 1, only: ScanSellerApplicationDocumentJob
    assert_redirected_to edit_seller_application_path
    document = @version.documents.last
    assert_equal "pending", document.scan_status

    get seller_application_document_path(document)
    assert_response :forbidden

    document.update!(scan_status: "clean", scan_result: "clean", scanned_at: Time.current)
    get seller_application_document_path(document)

    assert_response :success
    assert_equal "application/pdf", response.media_type
    assert_equal "%PDF-1.4\ncontenu de test", response.body
    assert_match(/attachment/, response.headers["Content-Disposition"])
    assert_equal "document_uploaded", @application.events.first.event_type

    delete seller_application_document_path(document)

    assert_redirected_to edit_seller_application_path
    assert_equal "document_removed", @application.events.last.event_type
    assert_equal @user, @application.events.last.actor
  end

  test "invalid file is rejected with a visible validation message" do
    with_uploaded_pdf("faux.pdf", "contenu qui n'est pas un PDF") do |file|
      post seller_application_documents_path, params: {
        seller_document_requirement_id: @requirement.id,
        file: file
      }
    end

    assert_response :unprocessable_entity
    assert_select "[role=alert]"
    assert_match I18n.t("seller_applications.errors.file_type_invalid"), response.body
    assert_no_enqueued_jobs only: ScanSellerApplicationDocumentJob
    assert_empty @version.documents
  end

  test "platform administrator needs an access reason to download a clean document" do
    document = @version.documents.create!(
      requirement_name: @requirement.name,
      seller_document_requirement: @requirement,
      file: { io: StringIO.new("%PDF-1.4\ncontenu privé"), filename: "privé.pdf", content_type: "application/pdf" }
    )
    document.update!(scan_status: "clean", scan_result: "clean", scanned_at: Time.current)
    sign_out
    admin = users(:two)
    admin.webauthn_credentials.create!(credential_id: "document-review-admin", public_key: "public-key", name: "Clé de revue")
    MfaRecoveryCode.generate_for!(user: admin)
    PlatformAdminPromotion.call(user: admin)
    sign_in_as(admin)
    Current.session.update!(mfa_verified_at: Time.current)

    get seller_application_document_path(document)
    assert_response :forbidden

    post access_admin_seller_application_path(@application), params: { access_reason: "Support request 42" }
    assert_redirected_to admin_seller_application_path(@application)
    get seller_application_document_path(document)

    assert_response :success
    assert PlatformAdminAccessLog.exists?(actor: admin, subject_type: "SellerApplicationDocument", subject_id: document.id.to_s, reason: "Support request 42")
  end

  test "another account cannot download a clean document" do
    document = @version.documents.create!(
      requirement_name: @requirement.name,
      seller_document_requirement: @requirement,
      file: { io: StringIO.new("%PDF-1.4\ncontenu privé"), filename: "privé.pdf", content_type: "application/pdf" }
    )
    document.update!(scan_status: "clean", scan_result: "clean", scanned_at: Time.current)
    sign_out
    sign_in_as(users(:two))

    get seller_application_document_path(document)

    assert_response :not_found
  end

  test "an accepted applicant can submit only one pending replacement" do
    @application.update!(status: "accepted")
    original = @version.documents.create!(
      requirement_name: @requirement.name, seller_document_requirement: @requirement,
      file: { io: StringIO.new("%PDF-1.4\nancien"), filename: "ancien.pdf", content_type: "application/pdf" }
    )
    original.update!(scan_status: "clean")

    get seller_application_path
    assert_response :success
    assert_select "form[action='#{replace_seller_application_document_path(original)}']"
    with_uploaded_pdf("nouveau.pdf", "%PDF-1.4\nnouveau") do |file|
      post replace_seller_application_document_path(original), params: { file: file }
    end
    assert_redirected_to seller_application_path
    assert_enqueued_jobs 1, only: ScanSellerApplicationDocumentJob
    assert original.reload.clean?
    assert SellerApplicationDocument.exists?(replaces_document_id: original.id, scan_status: "pending")
    with_uploaded_pdf("doublon.pdf", "%PDF-1.4\ndoublon") do |file|
      post replace_seller_application_document_path(original), params: { file: file }
    end
    assert_redirected_to seller_application_path
    assert_equal I18n.t("flash.seller_applications.replacement_pending"), flash[:alert]
  end

  test "another user cannot replace an accepted applicant's document" do
    @application.update!(status: "accepted")
    original = @version.documents.create!(
      requirement_name: @requirement.name,
      file: { io: StringIO.new("%PDF-1.4\nancien"), filename: "ancien.pdf", content_type: "application/pdf" }
    )
    original.update!(scan_status: "clean")
    sign_out
    sign_in_as(users(:two))

    post replace_seller_application_document_path(original)
    assert_response :not_found
    assert original.reload.clean?
  end

  test "an applicant cannot replace documents after their shop closes" do
    @application.update!(status: "accepted")
    @user.update!(seller: true)
    shop = Shop.create!(user: @user, seller_application: @application, name: "Ferme")
    original = @version.documents.create!(
      requirement_name: @requirement.name,
      file: { io: StringIO.new("%PDF-1.4\nancien"), filename: "ancien.pdf", content_type: "application/pdf" }
    )
    original.update!(scan_status: "clean")
    shop.update!(closed_at: Time.current)

    get seller_application_path
    assert_response :success
    assert_select "form[action='#{replace_seller_application_document_path(original)}']", count: 0
    post replace_seller_application_document_path(original)
    assert_response :forbidden
    assert original.reload.clean?
    assert_no_enqueued_jobs only: ScanSellerApplicationDocumentJob
  end

  test "a replacement awaiting retention cleanup cannot itself be replaced" do
    @application.update!(status: "accepted")
    original = @version.documents.create!(
      requirement_name: @requirement.name,
      file: { io: StringIO.new("%PDF-1.4\nancien"), filename: "ancien.pdf", content_type: "application/pdf" }
    )
    original.update!(scan_status: "clean")
    replacement = @version.documents.create!(
      requirement_name: @requirement.name, replaces_document: original,
      file: { io: StringIO.new("%PDF-1.4\nnouveau"), filename: "nouveau.pdf", content_type: "application/pdf" }
    )
    replacement.update!(scan_status: "clean")

    post replace_seller_application_document_path(replacement)
    assert_response :forbidden
    assert original.reload.clean?
    assert replacement.reload.clean?
    assert_equal original.id, replacement.replaces_document_id
    assert_no_enqueued_jobs only: ScanSellerApplicationDocumentJob
  end

  private
    def with_uploaded_pdf(filename, content)
      Tempfile.create([ "seller-document", ".pdf" ]) do |file|
        file.binmode
        file.write(content)
        file.rewind
        yield Rack::Test::UploadedFile.new(file, "application/pdf", true, original_filename: filename)
      end
    end
end

require "test_helper"

require_relative "../test_helpers/fake_clamd_helper"

class ScanSellerApplicationDocumentJobTest < ActiveJob::TestCase
  include FakeClamdHelper
  test "unavailable scanner rejects and purges the document" do
    application = SellerApplication.create!(user: users(:one))
    document = create_document(application)

    previous_scanner_host = ENV.delete("CLAMD_HOST")
    begin
      ScanSellerApplicationDocumentJob.perform_now(document.id)
    ensure
      previous_scanner_host ? ENV["CLAMD_HOST"] = previous_scanner_host : ENV.delete("CLAMD_HOST")
    end

    document.reload
    assert_equal "rejected", document.scan_status
    assert_equal "scanner_unavailable", document.scan_result
    assert_not document.file.attached?
    assert document.scanned_at
    assert_equal "document_scan_rejected", application.events.last.event_type
  end

  test "infected scan rejects and purges the document" do
    application = SellerApplication.create!(user: users(:one))
    document = create_document(application)

    with_clamd_response("stream: Eicar-Signature FOUND") do
      ScanSellerApplicationDocumentJob.perform_now(document.id)
    end

    document.reload
    assert_equal "rejected", document.scan_status
    assert_equal "infected", document.scan_result
    assert_not document.file.attached?
    assert document.scanned_at
    assert_equal "document_scan_rejected", application.events.last.event_type
  end

  test "repeated clean replacement scans leave other applications untouched" do
    application = SellerApplication.create!(user: users(:one), status: "accepted")
    other_application = SellerApplication.create!(user: users(:two), status: "accepted")
    original = create_document(application)
    original.update!(scan_status: "clean")
    other_document = create_document(other_application)
    other_document.update!(scan_status: "clean")
    other_blob = other_document.file.blob
    replacement = original.seller_application_version.documents.create!(
      requirement_name: original.requirement_name, replaces_document: original,
      file: { io: StringIO.new("%PDF-1.4\nnouveau"), filename: "nouveau.pdf", content_type: "application/pdf" }
    )

    with_clamd_response("stream: OK") do
      perform_enqueued_jobs { ScanSellerApplicationDocumentJob.perform_now(replacement.id) }
    end
    ScanSellerApplicationDocumentJob.perform_now(replacement.id)

    assert replacement.reload.clean?
    assert_not SellerApplicationDocument.exists?(original.id)
    assert other_document.reload.clean?
    assert other_blob.service.exist?(other_blob.key)
  end

    test "a clean replacement removes the original file only after scanning" do
      application = SellerApplication.create!(user: users(:one), status: "accepted")
      original = create_document(application)
      original.update!(scan_status: "clean")
      blob = original.file.blob
      replacement = original.seller_application_version.documents.create!(
        requirement_name: original.requirement_name, replaces_document: original,
        file: { io: StringIO.new("%PDF-1.4\nnouveau"), filename: "nouveau.pdf", content_type: "application/pdf" }
      )
      assert SellerApplicationDocument.exists?(original.id)

      with_clamd_response("stream: OK") do
        perform_enqueued_jobs { ScanSellerApplicationDocumentJob.perform_now(replacement.id) }
      end

      assert replacement.reload.clean?
      assert_nil replacement.replaces_document_id
      assert_not SellerApplicationDocument.exists?(original.id)
      assert_not ActiveStorage::Blob.exists?(blob.id)
      assert_not blob.service.exist?(blob.key)
    end

    test "an infected replacement preserves the original and allows a new attempt" do
      application = SellerApplication.create!(user: users(:one), status: "accepted")
      original = create_document(application)
      original.update!(scan_status: "clean")
      replacement = original.seller_application_version.documents.create!(
        requirement_name: original.requirement_name, replaces_document: original,
        file: { io: StringIO.new("%PDF-1.4\nnouveau"), filename: "nouveau.pdf", content_type: "application/pdf" }
      )

      with_clamd_response("stream: Eicar-Signature FOUND") do
        ScanSellerApplicationDocumentJob.perform_now(replacement.id)
      end

      assert original.reload.clean?
      assert_equal "rejected", replacement.reload.scan_status
      assert_nil replacement.replaces_document_id
      assert_not replacement.file.attached?
    end

    test "a hold preserves the original after a clean scan until retention runs after release" do
      application = SellerApplication.create!(user: users(:one), status: "accepted")
      original = create_document(application)
      original.update!(scan_status: "clean")
      replacement = original.seller_application_version.documents.create!(
        requirement_name: original.requirement_name, replaces_document: original,
        file: { io: StringIO.new("%PDF-1.4\nnouveau"), filename: "nouveau.pdf", content_type: "application/pdf" }
      )
      admin = users(:two)
      admin.webauthn_credentials.create!(credential_id: SecureRandom.hex, public_key: "key", name: "Clé")
      MfaRecoveryCode.generate_for!(user: admin)
      PlatformAdminPromotion.call(user: admin)
      Current.session = admin.sessions.create!(mfa_verified_at: Time.current)
      hold = RetentionHold.place!(record: application, reason: "Contestation", actor: admin)

      with_clamd_response("stream: OK") { ScanSellerApplicationDocumentJob.perform_now(replacement.id) }
      assert original.reload.clean?
      assert replacement.reload.clean?
      RetentionPurgeJob.perform_now
      assert SellerApplicationDocument.exists?(original.id)

      hold.release!(actor: admin)
      perform_enqueued_jobs { RetentionPurgeJob.perform_now }
      assert_not SellerApplicationDocument.exists?(original.id)
      assert_nil replacement.reload.replaces_document_id
    ensure
      Current.reset
    end

  private

  def create_document(application)
    application.versions.create!.documents.create!(
      requirement_name: "Justificatif d'activité",
      file: { io: StringIO.new("%PDF-1.4\ncontenu de test"), filename: "justificatif.pdf", content_type: "application/pdf" }
    )
  end
end

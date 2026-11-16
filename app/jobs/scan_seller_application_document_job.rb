class ScanSellerApplicationDocumentJob < ApplicationJob
  queue_as :default

  def perform(document_id)
    document = SellerApplicationDocument.find(document_id)
    application = document.seller_application_version.seller_application
    application.with_lock do
      document.with_lock do
        return unless document.scan_status == "pending" && document.file.attached?

        result = ClamAvDocumentScanner.scan(document.file.blob)
        if result == :clean
          document.update!(scan_status: "clean", scan_result: "clean", scanned_at: Time.current)
          if document.replaces_document && !RetentionHold.active.exists?(record_type: "SellerApplication", record_id: application.id)
            original = document.replaces_document
            document.update!(replaces_document: nil)
            original.destroy!
          end
        else
          document.file.purge
          document.update!(scan_status: "rejected", scan_result: result.to_s, scanned_at: Time.current, replaces_document: nil)
          application.events.create!(
            actor: nil,
            seller_application_version: document.seller_application_version,
            event_type: "document_scan_rejected",
            from_status: application.status,
            to_status: application.status,
            reason: nil,
            occurred_at: Time.current
          )
        end
      end
    end
  end
end

class ScanProductReviewAttachmentJob < ApplicationJob
  queue_as :default

  def perform(shop_id, attachment_id)
    shop = Shop.find_by(id: shop_id)
    return unless shop

    ActsAsTenant.with_tenant(shop) do
      attachment = ProductReviewAttachment.find_by(id: attachment_id)
      return unless attachment

      attachment.product_moderation_review.product.with_lock do
        attachment.lock!
        return unless attachment.scan_status == "pending" && attachment.blob

        result = ClamAvDocumentScanner.scan(attachment.blob)
        if result == :clean
          attachment.update!(scan_status: "clean", scan_result: "clean", scanned_at: Time.current)
        else
          blob = attachment.blob
          attachment.update!(scan_status: "rejected", scan_result: result.to_s, scanned_at: Time.current, blob: nil)
          blob.purge
        end
      end
    end
  end
end

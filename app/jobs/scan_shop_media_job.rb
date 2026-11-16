class ScanShopMediaJob < ApplicationJob
  queue_as :default
  retry_on StandardError, wait: 30.seconds, attempts: 5

  def perform(shop_id, media_id)
    shop = Shop.find_by(id: shop_id)
    return unless shop

    ActsAsTenant.with_tenant(shop) do
      shop.with_lock do
        media = ShopMedia.lock.find_by(id: media_id)
        return unless media&.scan_status == "pending" && media.blob

        result = ClamAvDocumentScanner.scan(media.blob)

        if result == :clean
          media.update!(scan_status: "clean", scan_result: "clean", scanned_at: Time.current)
        else
          blob = media.blob
          failure = %i[infected scanner_unavailable scanner_error].include?(result) ? result.to_s : "scanner_error"
          media.update!(scan_status: "rejected", scan_result: failure,
            scanned_at: Time.current, blob: nil)
          blob.purge
        end
      end
    end
  end
end

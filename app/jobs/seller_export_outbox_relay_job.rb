class SellerExportOutboxRelayJob < ApplicationJob
  queue_as :seller_exports

  def perform
    SellerExportOutboxRelay.call!
  end
end

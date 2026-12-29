class BillingSuspectedDeliveryMonitorJob < ApplicationJob
  queue_as :default
  self.queue_adapter = :solid_queue if Rails.env.test?

  def perform
    BillingIncidentMonitor.scan_suspected!(before: 15.minutes.ago)
    Rails.logger.info("billing_suspected_delivery_scan_completed at=#{Time.current.utc.iso8601(6)}")
  end
end

class BillingIncidentMonitorJob < ApplicationJob
  queue_as :default

  def perform
    BillingIncidentMonitor.scan!
  end
end

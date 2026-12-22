class BillingIncidentOwnerProjectionJob < ApplicationJob
  queue_as :default

  def perform(shop_id)
    BillingIncidentMonitor.project_owner!(shop: Shop.find(shop_id))
  end
end

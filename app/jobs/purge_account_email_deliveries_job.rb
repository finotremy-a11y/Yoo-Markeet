class PurgeAccountEmailDeliveriesJob < ApplicationJob
  queue_as :default

  def perform(at: Time.current)
    AccountEmailDelivery.where("created_at <= ?", at - 24.hours).delete_all
  end
end

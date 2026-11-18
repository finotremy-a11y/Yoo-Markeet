class CommunicationDeliveryDispatchJob < ApplicationJob
  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      CommunicationRecipient.where(status: "pending").order(:id).find_each do |recipient|
        CommunicationDeliveryJob.perform_later(recipient.id)
      end
    end
  end
end

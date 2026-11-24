class CommunicationDeliveryDispatchJob < ApplicationJob
  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      NotificationEmailAttempt.recover(CommunicationRecipient.where(channel: "email"))
      paused = CommunicationDeliveryPause.open.select(:communication_id)
      CommunicationRecipient.where(status: "pending", attempts: ...NotificationEmailAttempt::LIMIT)
        .where.not(communication_id: paused).order(:id).find_each do |recipient|
        CommunicationDeliveryJob.perform_later(recipient.id)
      end
    end
  end
end

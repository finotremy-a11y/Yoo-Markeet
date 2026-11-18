class MessageNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform
    MessageNotification.where(status: "pending").find_each do |notification|
      MessageNotificationEmailJob.perform_later(notification.id)
    end
  end
end

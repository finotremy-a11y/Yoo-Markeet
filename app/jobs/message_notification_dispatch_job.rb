class MessageNotificationDispatchJob < ApplicationJob
  queue_as :default

  def perform
    NotificationEmailAttempt.recover(MessageNotification.all)
    MessageNotification.where(status: "pending", attempts: ...NotificationEmailAttempt::LIMIT).find_each do |notification|
      MessageNotificationEmailJob.perform_later(notification.id)
    end
  end
end

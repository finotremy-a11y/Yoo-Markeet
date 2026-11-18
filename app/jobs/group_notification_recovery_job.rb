class GroupNotificationRecoveryJob < ApplicationJob
  queue_as :default

  def perform
    ActsAsTenant.without_tenant do
      NotificationEmailAttempt.recover_scheduled(GroupNotification.all)
      GroupNotification.pending_email.find_each do |notification|
        GroupNotificationDispatchJob.perform_later(notification.shop_id, notification.id)
      end
    end
  end
end

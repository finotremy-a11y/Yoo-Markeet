class ServiceNotificationEmailJob < ApplicationJob
  queue_as :default

  def perform(event_id)
    event = ServiceNotificationEvent.find_by(id: event_id, kind: "password_changed")
    return unless event

    attempt = NotificationEmailAttempt.claim(event, status: :email_status, attempts: :email_attempts,
      started: :email_attempted_at)
    return unless attempt

    ServiceNotificationEvent.transaction do
      user = User.lock("FOR NO KEY UPDATE").find_by(id: event.user_id)
      delivery = ServiceNotificationEvent.lock.find_by(id: event.id)
      return unless NotificationEmailAttempt.current?(delivery, attempt, status: :email_status, attempts: :email_attempts)

      addresses = user&.personal_history_access? ? user.alert_email_addresses : []
      return delivery.update!(email_status: "suppressed") if addresses.empty?

      NotificationEmailAttempt.deliver(delivery, status: :email_status) do
        ServiceNotificationMailer.password_changed(addresses).deliver_now
      end
    end
  end
end

class ServiceNotificationEmailJob < ApplicationJob
  queue_as :default

  def perform(event_id)
    event = ServiceNotificationEvent.find_by(id: event_id, kind: "password_changed")
    return unless event

    addresses = []
    event.with_lock do
      return unless event.email_status.in?(%w[pending failed]) && event.email_attempts < 5

      user = User.find_by(id: event.user_id)
      addresses = user&.alert_email_addresses || []
      if addresses.empty?
        event.update!(email_status: "suppressed")
        return
      end
      event.update!(email_status: "sending", email_attempts: event.email_attempts + 1,
        email_attempted_at: Time.current, last_error_code: nil)
    end
    begin
      ServiceNotificationMailer.password_changed(addresses).deliver_now
      event.update!(email_status: "sent")
    rescue StandardError => error
      status = error.is_a?(Net::SMTPFatalError) || error.is_a?(Net::SMTPSyntaxError) ? "failed" : "unknown"
      event.update!(email_status: status, last_error_code: error.class.name.to_s.first(120))
    end
  end
end

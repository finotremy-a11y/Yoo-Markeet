class OrderNotificationMailer < ApplicationMailer
  include FilteredMailPayload

  def notice(notification, addresses)
    required_mail(
      to: addresses,
      subject: I18n.t("order_notifications.#{notification.kind}.subject"),
      content_type: "text/plain; charset=UTF-8",
      body: notification.message
    )
  end
end

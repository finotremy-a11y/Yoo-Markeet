class ServiceNotificationMailer < ApplicationMailer
  include FilteredMailPayload

  def password_changed(addresses)
    required_mail(to: addresses, subject: I18n.t("personal_notifications.events.password_changed"),
      content_type: "text/plain; charset=UTF-8",
      body: I18n.t("personal_notifications.password_changed_body", url: account_url))
  end
end

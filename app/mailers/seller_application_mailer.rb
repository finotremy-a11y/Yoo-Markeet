class SellerApplicationMailer < ApplicationMailer
  def received(application)
    @application = application
    mail to: application.user.email_address, subject: I18n.t("mailers.seller_applications.received.subject")
  end

  def information_requested(application, reason)
    @application = application
    @reason = reason
    mail to: application.user.email_address, subject: I18n.t("mailers.seller_applications.information_requested.subject")
  end

  def accepted(application)
    @application = application
    mail to: application.user.email_address, subject: I18n.t("mailers.seller_applications.accepted.subject")
  end

  def rejected(application, reason)
    @application = application
    @reason = reason
    mail to: application.user.email_address, subject: I18n.t("mailers.seller_applications.rejected.subject")
  end
end

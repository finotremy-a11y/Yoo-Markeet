class MessageMailer < ApplicationMailer
  include FilteredMailPayload

  def notice(notification, addresses)
    @conversation = notification.message.conversation
    mail(to: addresses, subject: I18n.t("messaging.mail_subject")) do |format|
      format.text { render plain: I18n.t("messaging.mail_body", url: conversation_url(@conversation)) }
    end
  end
end

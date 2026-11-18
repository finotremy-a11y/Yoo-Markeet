class MessageAttachmentFailureMailer < ApplicationMailer
  include FilteredMailPayload

  def failure(message_id)
    message = Message.includes(:author).find_by(id: message_id)
    return unless message

    addresses = message.author.alert_email_addresses
    return if addresses.empty?

    required_mail(
      to: addresses,
      subject: I18n.t("message_attachments.failure.subject"),
      content_type: "text/plain; charset=UTF-8",
      body: I18n.t("message_attachments.failure.body")
    )
  end
end

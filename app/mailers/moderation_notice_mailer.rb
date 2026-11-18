class ModerationNoticeMailer < ApplicationMailer
  include FilteredMailPayload

  def decision(notice)
    required_mail(to: notice.recipient.alert_email_addresses,
      subject: I18n.t("communication_moderation.email_subject"), content_type: "text/plain; charset=UTF-8",
      body: I18n.t("communication_moderation.email_body", url: moderation_review_url(notice.communication_moderation_event_id)))
  end
end

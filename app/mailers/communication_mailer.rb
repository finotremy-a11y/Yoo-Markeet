class CommunicationMailer < ApplicationMailer
  include FilteredMailPayload

  def notice(recipient_id)
    recipient = CommunicationRecipient.includes(:communication, :user).find_by(id: recipient_id)
    raise ActiveRecord::RecordNotFound unless recipient

    @communication = recipient.communication
    @user = recipient.user
    mail(to: @user.alert_email_addresses, subject: I18n.t("communications.email_subject")) do |format|
      format.text do
        render plain: [
          @communication.subject,
          "",
          @communication.body,
          "",
          I18n.t("communications.email_link", url: communication_url(@communication))
        ].join("\n")
      end
    end
  end
end

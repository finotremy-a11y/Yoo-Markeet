class GroupMailer < ApplicationMailer
  include FilteredMailPayload

  def invitation(invitation, token)
    @group_name = invitation.group.name
    @role = invitation.role
    @invitation_url = show_group_invitation_url(token:)
    required_mail(
      to: invitation.recipient_email,
      subject: I18n.t("group_mailer.invitation.subject", group: @group_name),
      content_type: "text/plain; charset=UTF-8",
      body: I18n.t("group_mailer.invitation.body", group: @group_name, role: I18n.t("groups.roles.#{@role}"),
        url: @invitation_url)
    )
  end

  def notification(notification)
    @notification = notification
    @group = notification.group
    required_mail(
      to: notification.recipient.alert_email_addresses,
      subject: I18n.t("group_mailer.notifications.#{notification.kind}.subject", group: @group.name),
      content_type: "text/plain; charset=UTF-8",
      body: I18n.t("group_mailer.notifications.#{notification.kind}.body", group: @group.name)
    )
  end
end

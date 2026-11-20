class ShopStaffMailer < ApplicationMailer
  include FilteredMailPayload

  # Sent synchronously by ShopStaffWorkflow: the clear token is never stored in a job.
  def invitation(invitation, token)
    shop_name = invitation.shop.name
    required_mail(
      to: invitation.recipient_email,
      subject: I18n.t("shop_staff_mailer.invitation.subject", shop: shop_name),
      content_type: "text/plain; charset=UTF-8",
      body: I18n.t("shop_staff_mailer.invitation.body", shop: shop_name,
        permissions: permission_labels(invitation.permissions),
        expires_at: I18n.l(invitation.expires_at, format: :long), url: show_shop_staff_invitation_url(token:))
    )
  end

  private
    def permission_labels(keys)
      return I18n.t("shop_staff.no_permission") if keys.empty?

      keys.map { I18n.t("shop_staff.permissions.#{_1}") }.join(", ")
    end
end

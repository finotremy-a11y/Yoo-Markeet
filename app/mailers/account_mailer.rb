class AccountMailer < ApplicationMailer
  include FilteredMailPayload

  def email_verification(user, token)
    @user = user
    @verification_url = email_verification_url(token: token)
    mail to: user.email_address, subject: I18n.t("mailers.account.email_verification.subject")
  end

  def email_change_confirmation(user, token)
    @user = user
    @confirmation_url = email_change_url(token: token)
    mail to: user.pending_email_address, subject: I18n.t("mailers.account.email_change_confirmation.subject")
  end

  def email_change_alert(user, former_address)
    @new_address = user.pending_email_address
    mail to: former_address, subject: I18n.t("mailers.account.email_change_alert.subject")
  end

  def email_change_completed(former_address, new_address)
    @new_address = new_address
    mail to: former_address, subject: I18n.t("mailers.account.email_change_completed.subject")
  end

  def secondary_email_confirmation(user, token)
    @confirmation_url = secondary_email_confirmation_url(token: token)
    mail to: user.pending_secondary_email_address, subject: I18n.t("mailers.account.secondary_email_confirmation.subject")
  end

  def secondary_email_alert(user, former_address)
    @new_address = user.pending_secondary_email_address
    mail to: former_address, subject: I18n.t("mailers.account.secondary_email_alert.subject")
  end

  def secondary_email_added(user)
    mail to: user.email_address, subject: I18n.t("mailers.account.secondary_email_added.subject")
  end

  def platform_admin_recovery_alert
    mail to: params[:recipient], subject: I18n.t("mailers.account.platform_admin_recovery_alert.subject")
  end

  def closure_confirmation
    mail to: params[:recipient], subject: I18n.t("mailers.account.closure_confirmation.subject")
  end

  # Outbox variants: rendered only from AccountMailDelivery snapshots, never from the current user state.
  def outbox_email_verification
    outbox_link_mail("mailers.account.email_verification", "single_use", email_verification_url(token: params.fetch(:token)))
  end

  def outbox_email_change_confirmation
    outbox_link_mail("mailers.account.email_change_confirmation", "email_change", email_change_url(token: params.fetch(:token)))
  end

  def outbox_secondary_email_confirmation
    outbox_link_mail("mailers.account.secondary_email_confirmation", "single_use",
      secondary_email_confirmation_url(token: params.fetch(:token)))
  end

  def outbox_password_reset
    outbox_link_mail("mailers.password_reset", "password_reset", edit_password_url(params.fetch(:token)))
  end

  def outbox_email_change_alert
    outbox_alert_mail("email_change_alert")
  end

  def outbox_email_change_completed
    outbox_alert_mail("email_change_completed")
  end

  def outbox_secondary_email_alert
    outbox_alert_mail("secondary_email_alert")
  end

  def outbox_secondary_email_added
    outbox_alert_mail("secondary_email_added")
  end

  private
    # The URL and deadline are computed once so the text and HTML parts carry the same link.
    def outbox_link_mail(scope, expiration, url)
      @introduction = I18n.t("#{scope}.introduction")
      @link_label = I18n.t("#{scope}.link")
      @url = url
      deadline = I18n.l(params.fetch(:expires_at).in_time_zone("Europe/Paris"),
        format: I18n.t("mailers.account_outbox.deadline_format"))
      @expiration = I18n.t("mailers.account_outbox.expiration.#{expiration}", deadline:)
      required_mail to: params.fetch(:recipient), subject: I18n.t("#{scope}.subject"), template_name: "outbox_link"
    end

    def outbox_alert_mail(kind)
      @new_address = params[:new_address]
      required_mail to: params.fetch(:recipient), subject: I18n.t("mailers.account.#{kind}.subject"), template_name: kind
    end
end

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
end

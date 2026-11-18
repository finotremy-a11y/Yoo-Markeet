class PasswordsMailer < ApplicationMailer
  include FilteredMailPayload

  def reset(user)
    @user = user
    mail subject: I18n.t("mailers.password_reset.subject"), to: user.email_address
  end
end

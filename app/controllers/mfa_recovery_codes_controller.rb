class MfaRecoveryCodesController < ApplicationController
  def create
    authorize Current.user, :update?
    unless Current.user.authenticate(params[:current_password])
      return redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
    end
    unless Current.user.webauthn_credentials.exists?
      return redirect_to account_path, alert: t("flash.passkeys.required_before_recovery_codes")
    end

    @recovery_codes = MfaRecoveryCode.generate_for!(user: Current.user)
  end
end

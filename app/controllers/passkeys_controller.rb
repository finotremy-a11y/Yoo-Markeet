class PasskeysController < ApplicationController
  before_action :require_verified_email
  rate_limit to: 8, within: 3.minutes, only: %i[options create], with: -> { render json: { error: t("flash.passkeys.rate_limited") }, status: :too_many_requests }

  def options
    authorize Current.user, :update?
    unless Current.user.authenticate(params[:current_password])
      return render json: { error: t("flash.accounts.current_password_invalid") }, status: :unprocessable_entity
    end

    handle = Current.user.webauthn_user_handle || WebAuthn.generate_user_handle
    Current.user.update!(webauthn_user_handle: handle) unless Current.user.webauthn_user_handle
    options = WebAuthn::Credential.options_for_create(
      user: { id: handle, name: Current.user.email_address, display_name: Current.user.email_address },
      exclude: Current.user.webauthn_credentials.pluck(:credential_id),
      authenticator_selection: { resident_key: "required", user_verification: "required" }
    )
    session[:passkey_creation_challenge] = options.challenge
    session[:passkey_creation_started_at] = Time.current.to_i
    render json: options
  end

  def create
    authorize Current.user, :update?
    challenge = session.delete(:passkey_creation_challenge)
    started_at = session.delete(:passkey_creation_started_at)
    unless challenge && started_at && started_at > 5.minutes.ago.to_i
      return render json: { error: t("flash.passkeys.expired_challenge") }, status: :unprocessable_entity
    end
    unless Current.user.authenticate(params[:current_password])
      return render json: { error: t("flash.accounts.current_password_invalid") }, status: :unprocessable_entity
    end

    credential = WebAuthn::Credential.from_create(params.require(:publicKeyCredential).to_unsafe_h)
    credential.verify(challenge, user_verification: true)
    Current.user.webauthn_credentials.create!(
      credential_id: credential.id,
      public_key: credential.public_key,
      sign_count: credential.sign_count,
      name: params[:name].to_s.squish.presence || t("accounts.default_passkey_name")
    )
    render json: { redirect_url: account_path }
  rescue WebAuthn::Error
    render json: { error: t("flash.passkeys.invalid_credential") }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    render json: { error: t("flash.passkeys.credential_already_registered") }, status: :unprocessable_entity
  end

  def destroy
    user = Current.user
    authorize user, :update?
    credential = user.webauthn_credentials.find(params[:id])
    unless user.authenticate(params[:current_password])
      return redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
    end
    if user.platform_admin? && user.webauthn_credentials.count <= 1
      return redirect_to account_path, alert: t("flash.passkeys.last_admin_passkey")
    end

    credential.destroy!
    user.mfa_recovery_codes.delete_all unless user.webauthn_credentials.exists?
    user.sessions.where.not(id: Current.session.id).destroy_all
    redirect_to account_path, notice: t("flash.passkeys.removed")
  end
end

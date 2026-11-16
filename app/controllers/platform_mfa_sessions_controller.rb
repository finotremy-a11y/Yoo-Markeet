class PlatformMfaSessionsController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  skip_after_action :verify_policy_scoped
  rate_limit to: 8, within: 3.minutes, only: :create, with: -> { render json: { error: t("flash.platform_mfa.invalid_factor") }, status: :too_many_requests }

  def new
    redirect_to new_session_path unless pending_user
  end

  def options
    user = pending_user
    return render json: { error: t("flash.platform_mfa.invalid_factor") }, status: :unprocessable_entity unless user

    options = WebAuthn::Credential.options_for_get(
      allow: user.webauthn_credentials.pluck(:credential_id),
      user_verification: "required"
    )
    session[:platform_mfa_authentication_challenge] = options.challenge
    session[:platform_mfa_authentication_started_at] = Time.current.to_i
    render json: options
  end

  def create
    user = pending_user
    return invalid_factor unless user

    verified = if params[:recovery_code].present?
      MfaRecoveryCode.consume!(user: user, code: params[:recovery_code].to_s.strip.upcase)
    else
      verify_passkey(user)
    end
    return invalid_factor unless verified

    return_to = session[:return_to_after_authenticating]
    reset_session
    session[:return_to_after_authenticating] = return_to if return_to
    start_new_session_for(user, mfa_verified: true)
    destination = after_authentication_url

    if request.format.json?
      render json: { redirect_url: destination }
    else
      redirect_to destination
    end
  rescue WebAuthn::Error
    invalid_factor
  end

  private
    def pending_user
      user_id = session[:pending_platform_mfa_user_id]
      started_at = session[:pending_platform_mfa_started_at]
      unless user_id && started_at && started_at > 5.minutes.ago.to_i
        clear_pending_authentication
        return
      end

      User.find_by(id: user_id, platform_admin: true, account_closed_at: nil)
    end

    def verify_passkey(user)
      challenge = session.delete(:platform_mfa_authentication_challenge)
      started_at = session.delete(:platform_mfa_authentication_started_at)
      return false unless challenge && started_at && started_at > 5.minutes.ago.to_i

      credential = WebAuthn::Credential.from_get(params.require(:publicKeyCredential).to_unsafe_h)
      stored_credential = user.webauthn_credentials.find_by(credential_id: credential.id)
      return false unless stored_credential

      verified = false
      stored_credential.with_lock do
        credential.verify(
          challenge,
          public_key: stored_credential.public_key,
          sign_count: stored_credential.sign_count,
          user_verification: true
        )
        stored_credential.update!(sign_count: credential.sign_count, last_used_at: Time.current)
        verified = true
      end
      verified
    end

    def clear_pending_authentication
      session.delete(:pending_platform_mfa_user_id)
      session.delete(:pending_platform_mfa_started_at)
      session.delete(:platform_mfa_authentication_challenge)
      session.delete(:platform_mfa_authentication_started_at)
    end

    def invalid_factor
      clear_pending_authentication
      if request.format.json?
        render json: { error: t("flash.platform_mfa.invalid_factor") }, status: :unprocessable_entity
      else
        redirect_to new_session_path, alert: t("flash.platform_mfa.invalid_factor")
      end
    end
end

class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[new create]
  skip_after_action :verify_authorized
  skip_after_action :verify_policy_scoped
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: t("flash.rate_limited") }

  def new
  end

  def create
    session.delete(:pending_platform_mfa_user_id)
    session.delete(:pending_platform_mfa_started_at)

    if (user = User.authenticate_by(params.permit(:email_address, :password))) && user.personal_history_access?
      if user.platform_admin?
        if user.platform_admin_mfa_configured?
          session[:pending_platform_mfa_user_id] = user.id
          session[:pending_platform_mfa_started_at] = Time.current.to_i
          redirect_to new_platform_mfa_session_path
        else
          redirect_to new_session_path, alert: t("flash.sessions.invalid_credentials")
        end
      else
        start_new_session_for user
        redirect_to after_authentication_url
      end
    else
      redirect_to new_session_path, alert: t("flash.sessions.invalid_credentials")
    end
  end

  def destroy
    terminate_session
    redirect_to new_session_path, status: :see_other
  end
end

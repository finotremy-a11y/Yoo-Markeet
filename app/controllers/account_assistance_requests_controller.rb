class AccountAssistanceRequestsController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  skip_after_action :verify_policy_scoped
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_account_assistance_request_path, alert: t("flash.rate_limited") }

  def new
    redirect_to account_path, notice: t("flash.account_assistance.use_email_change") if authenticated?
  end

  def create
    return redirect_to account_path, notice: t("flash.account_assistance.use_email_change") if authenticated?

    if AccountAssistanceRequest.submit(contact_email: params[:contact_email]) == :invalid
      redirect_to new_account_assistance_request_path, alert: t("flash.account_assistance.invalid_email")
    else
      redirect_to new_session_path, notice: t("flash.account_assistance.received")
    end
  end
end

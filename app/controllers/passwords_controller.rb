class PasswordsController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  skip_after_action :verify_policy_scoped
  before_action :set_user_by_token, only: %i[ edit update ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_password_path, alert: t("flash.rate_limited") }

  def new
  end

  def create
    user = User.find_by(email_address: params[:email_address].to_s.strip.downcase)
    if user&.email_verified? && !user.platform_admin? && AccountEmailDelivery.reserve!(user: user, purpose: "password_reset")
      PasswordsMailer.reset(user).deliver_later
    end

    redirect_to new_session_path, notice: t("flash.passwords.reset_instructions_sent")
  end

  def edit
  end

  def update
    changed = User.transaction do
      if @user.update(params.permit(:password, :password_confirmation))
        @user.sessions.destroy_all
        ServiceNotificationEvent.record_account!(user: @user, kind: "password_changed",
          event_key: "password_change:#{SecureRandom.uuid}")
        true
      end
    end
    if changed
      redirect_to new_session_path, notice: t("flash.passwords.reset_success")
    else
      redirect_to edit_password_path(params[:token]), alert: t("flash.passwords.passwords_do_not_match")
    end
  end

  private
    def set_user_by_token
      @user = User.find_by_password_reset_token!(params[:token])
      unless @user.active? && @user.email_verified? && !@user.platform_admin?
        redirect_to new_password_path, alert: t("flash.passwords.invalid_reset_link")
      end
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      redirect_to new_password_path, alert: t("flash.passwords.invalid_reset_link")
    end
end

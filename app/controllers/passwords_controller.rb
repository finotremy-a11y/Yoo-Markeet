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
    if AccountMailOutbox.enabled? && user
      AccountMailOutbox.password_reset(user:, address: params[:email_address].to_s.strip.downcase)
    elsif !AccountMailOutbox.enabled? && user&.email_verified? && !user.platform_admin? &&
        AccountEmailDelivery.reserve!(user: user, purpose: "password_reset")
      PasswordsMailer.reset(user).deliver_later
    end

    key = AccountMailOutbox.enabled? ? "flash.passwords.reset_instructions_queued" : "flash.passwords.reset_instructions_sent"
    redirect_to new_session_path, notice: t(key)
  end

  def edit
  end

  def update
    return update_outbox_password if AccountMailOutbox.enabled?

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
    def update_outbox_password
      result = :invalid
      @user.with_lock do
        valid = User.find_by_token_for(:account_mail_password_reset, params[:token])
        if valid&.id == @user.id && active_outbox_reset? && @user.active? && @user.email_verified? && !@user.platform_admin?
          if @user.update(params.permit(:password, :password_confirmation))
            @user.sessions.destroy_all
            ServiceNotificationEvent.record_account!(user: @user, kind: "password_changed",
              event_key: "password_change:#{SecureRandom.uuid}")
            result = :changed
          else
            result = :password_mismatch
          end
        end
      end
      case result
      when :changed
        redirect_to new_session_path, notice: t("flash.passwords.reset_success")
      when :password_mismatch
        redirect_to edit_password_path(params[:token]), alert: t("flash.passwords.passwords_do_not_match")
      else
        redirect_to new_password_path, alert: t("flash.passwords.invalid_reset_link")
      end
    end

    def set_user_by_token
      @user = if AccountMailOutbox.enabled?
        User.find_by_token_for!(:account_mail_password_reset, params[:token])
      else
        User.find_by_password_reset_token!(params[:token])
      end
      unless @user.active? && @user.email_verified? && !@user.platform_admin? &&
          (!AccountMailOutbox.enabled? || active_outbox_reset?)
        redirect_to new_password_path, alert: t("flash.passwords.invalid_reset_link")
      end
    rescue ActiveSupport::MessageVerifier::InvalidSignature, ActiveRecord::RecordNotFound
      redirect_to new_password_path, alert: t("flash.passwords.invalid_reset_link")
    end

    def active_outbox_reset?
      AccountMailDelivery.where(user_id: @user.id, kind: "password_reset",
        token_digest: Digest::SHA256.hexdigest(params[:token].to_s)).where("expires_at > ?", Time.current).exists?
    end
end

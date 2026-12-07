class SecondaryEmailsController < ApplicationController
  allow_unauthenticated_access only: %i[show update]
  skip_after_action :verify_authorized, only: %i[show update]
  skip_after_action :verify_policy_scoped
  before_action :set_user_by_token, only: %i[show update]

  def create
    user = Current.user
    authorize user, :update?
    if AccountMailOutbox.enabled?
      address = params[:secondary_email_address].to_s.strip.downcase
      result = AccountMailOutbox.secondary_change(user:, address:, password: params[:current_password])
      case result
      when :created then return redirect_to account_path, notice: t("flash.secondary_emails.instructions_queued")
      when :verification_required then return redirect_to account_path, alert: t("flash.email_changes.verification_required")
      when :invalid_password then return redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
      when :blank then return redirect_to account_path, alert: t("flash.secondary_emails.enter_address")
      when :unchanged then return redirect_to account_path, notice: t("flash.secondary_emails.unchanged")
      when :rate_limited then return redirect_to account_path, alert: t("flash.rate_limited")
      else return redirect_to account_path, alert: t("flash.email_changes.unavailable")
      end
    end
    unless user.email_verified?
      return redirect_to account_path, alert: t("flash.email_changes.verification_required")
    end
    unless user.authenticate(params[:current_password])
      return redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
    end

    secondary_address = params[:secondary_email_address].to_s.strip.downcase
    if secondary_address.blank?
      return redirect_to account_path, alert: t("flash.secondary_emails.enter_address")
    end
    if secondary_address == user.email_address || secondary_address == user.secondary_email_address
      return redirect_to account_path, notice: t("flash.secondary_emails.unchanged")
    end
    unless AccountEmailDelivery.reserve!(user: user, purpose: "secondary_email")
      return redirect_to account_path, alert: t("flash.rate_limited")
    end

    token = SecureRandom.urlsafe_base64(32)
    old_secondary_address = user.secondary_email_address if user.secondary_email_verified_at.present?
    user.with_lock do
      user.update!(
        pending_secondary_email_address: secondary_address,
        secondary_email_token_digest: Digest::SHA256.hexdigest(token),
        secondary_email_token_expires_at: 24.hours.from_now
      )
    end
    AccountMailer.secondary_email_confirmation(user, token).deliver_later
    AccountMailer.secondary_email_alert(user, old_secondary_address).deliver_later if old_secondary_address
    redirect_to account_path, notice: t("flash.secondary_emails.instructions_sent")
  end

  def show
  end

  def update
    confirmed = false
    @user.with_lock do
      if valid_confirmation_token?
        @user.update!(
          secondary_email_address: @user.pending_secondary_email_address,
          secondary_email_verified_at: Time.current,
          pending_secondary_email_address: nil,
          secondary_email_token_digest: nil,
          secondary_email_token_expires_at: nil
        )
        if AccountMailOutbox.enabled?
          AccountMailOutbox.add!(user: @user, kind: "secondary_email_added", recipient_role: "primary",
            recipient: @user.email_address)
        end
        confirmed = true
      end
    end

    if confirmed
      if AccountMailOutbox.enabled?
        AccountMailOutbox.schedule!
      else
        AccountMailer.secondary_email_added(@user).deliver_later
      end
      redirect_to authenticated? ? account_path : new_session_path, notice: t("flash.secondary_emails.confirmed")
    else
      redirect_to new_session_path, alert: t("flash.secondary_emails.invalid_link")
    end
  end

  def destroy
    user = Current.user
    authorize user, :update?
    unless user.authenticate(params[:current_password])
      return redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
    end

    user.with_lock do
      user.update!(
        secondary_email_address: nil,
        secondary_email_verified_at: nil,
        pending_secondary_email_address: nil,
        secondary_email_token_digest: nil,
        secondary_email_token_expires_at: nil
      )
    end
    redirect_to account_path, notice: t("flash.secondary_emails.removed")
  end

  private
    def set_user_by_token
      @user = User.find_by(secondary_email_token_digest: token_digest)
      unless @user && valid_confirmation_token?
        redirect_to new_session_path, alert: t("flash.secondary_emails.invalid_link")
      end
    end

    def valid_confirmation_token?
      @user.pending_secondary_email_address.present? && @user.secondary_email_token_digest == token_digest &&
        @user.secondary_email_token_expires_at&.future?
    end

    def token_digest
      Digest::SHA256.hexdigest(params[:token].to_s)
    end
end

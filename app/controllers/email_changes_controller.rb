class EmailChangesController < ApplicationController
  allow_unauthenticated_access only: %i[show update]
  skip_after_action :verify_authorized, only: %i[show update]
  skip_after_action :verify_policy_scoped
  before_action :set_user_by_token, only: %i[show update]

  def create
    user = Current.user
    authorize user, :update?
    email_address = params[:email_address].to_s.strip.downcase
    if AccountMailOutbox.enabled?
      result = AccountMailOutbox.primary_change(user:, address: email_address, password: params[:current_password])
      case result
      when :created then return redirect_to account_path, notice: t("flash.email_changes.instructions_queued")
      when :verification_required then return redirect_to account_path, alert: t("flash.email_changes.verification_required")
      when :invalid_password then return redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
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
    if email_address.blank? || email_address == user.email_address || User.exists?(email_address: email_address)
      return redirect_to account_path, alert: t("flash.email_changes.unavailable")
    end
    unless AccountEmailDelivery.reserve!(user: user, purpose: "email_change")
      return redirect_to account_path, alert: t("flash.rate_limited")
    end

    token = SecureRandom.urlsafe_base64(32)
    user.with_lock do
      user.update!(
        pending_email_address: email_address,
        email_change_token_digest: Digest::SHA256.hexdigest(token),
        email_change_token_expires_at: 24.hours.from_now
      )
    end
    AccountMailer.email_change_confirmation(user, token).deliver_later
    AccountMailer.email_change_alert(user, user.email_address).deliver_later
    redirect_to account_path, notice: t("flash.email_changes.instructions_sent")
  rescue ActiveRecord::RecordNotUnique
    redirect_to account_path, alert: t("flash.email_changes.unavailable")
  end

  def show
  end

  def update
    updated = false
    former_address = nil
    new_address = nil
    session_to_keep_id = Session.find_by(id: cookies.signed[:session_id], user_id: @user.id)&.id

    @user.with_lock do
      if valid_change_token?
        former_address = @user.email_address
        new_address = @user.pending_email_address
        changes = {
          email_address: new_address,
          email_verified_at: Time.current,
          pending_email_address: nil,
          email_change_token_digest: nil,
          email_change_token_expires_at: nil
        }
        if @user.has_attribute?(:account_mail_password_reset_generation)
          changes[:account_mail_password_reset_generation] = @user.account_mail_password_reset_generation + 1
        end
        if @user.update(changes)
          @user.sessions.where.not(id: session_to_keep_id).destroy_all
          if AccountMailOutbox.enabled?
            AccountMailOutbox.add!(user: @user, kind: "email_change_completed", recipient_role: "former_primary",
              recipient: former_address, details: new_address)
          end
          updated = true
        end
      end
    end

    if updated
      if AccountMailOutbox.enabled?
        AccountMailOutbox.schedule!
      else
        AccountMailer.email_change_completed(former_address, new_address).deliver_later
      end
      redirect_to authenticated? ? account_path : new_session_path, notice: t("flash.email_changes.confirmed")
    else
      redirect_to account_path, alert: t("flash.email_changes.invalid_link")
    end
  rescue ActiveRecord::RecordNotUnique
    redirect_to account_path, alert: t("flash.email_changes.unavailable")
  end

  private
    def set_user_by_token
      @user = User.find_by(email_change_token_digest: token_digest)
      unless @user && valid_change_token?
        redirect_to new_session_path, alert: t("flash.email_changes.invalid_link")
      end
    end

    def valid_change_token?
      @user.pending_email_address.present? && @user.email_change_token_digest == token_digest &&
        @user.email_change_token_expires_at&.future?
    end

    def token_digest
      Digest::SHA256.hexdigest(params[:token].to_s)
    end
end

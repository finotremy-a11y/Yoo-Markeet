class EmailVerificationsController < ApplicationController
  allow_unauthenticated_access only: %i[show update]
  skip_after_action :verify_authorized, only: %i[show update]
  skip_after_action :verify_policy_scoped

  def create
    user = Current.user
    authorize user, :update?

    if AccountMailOutbox.enabled?
      AccountMailOutbox.verification(user:)
    elsif !user.email_verified? && user.unverified_account_expires_at&.future? &&
        AccountEmailDelivery.reserve!(user: user, purpose: "email_verification")
      token = SecureRandom.urlsafe_base64(32)
      user.with_lock do
        user.update!(
          email_verification_token_digest: Digest::SHA256.hexdigest(token),
          email_verification_token_expires_at: 24.hours.from_now
        )
      end
      AccountMailer.email_verification(user, token).deliver_later
    end

    key = AccountMailOutbox.enabled? ? "flash.email_verifications.instructions_queued" : "flash.email_verifications.instructions_sent"
    redirect_to account_path, notice: t(key)
  end

  def show
    @user = verification_user
    redirect_to new_session_path, alert: t("flash.email_verifications.invalid_link") unless @user
  end

  def update
    user = verification_user
    verified = false

    if user
      user.with_lock do
        if user.email_verification_token_digest == token_digest &&
            user.email_verification_token_expires_at&.future? &&
            user.unverified_account_expires_at&.future? && !user.email_verified?
          user.update!(
            email_verified_at: Time.current,
            unverified_account_expires_at: nil,
            email_verification_token_digest: nil,
            email_verification_token_expires_at: nil
          )
          verified = true
        end
      end
    end

    if verified
      redirect_to authenticated? ? account_path : new_session_path, notice: t("flash.email_verifications.confirmed")
    else
      redirect_to new_session_path, alert: t("flash.email_verifications.invalid_link")
    end
  end

  private
    def verification_user
      User.find_by(
        email_verification_token_digest: token_digest
      ).then do |user|
        user if user && user.email_verification_token_expires_at&.future? &&
          user.unverified_account_expires_at&.future? && !user.email_verified?
      end
    end

    def token_digest
      Digest::SHA256.hexdigest(params[:token].to_s)
    end
end

class RegistrationsController < ApplicationController
  allow_unauthenticated_access
  skip_after_action :verify_authorized
  skip_after_action :verify_policy_scoped

  def new
    @user = User.new
  end

  def create
    @user = User.new(registration_params)
    token = SecureRandom.urlsafe_base64(32)
    @user.email_verification_token_digest = Digest::SHA256.hexdigest(token)
    @user.email_verification_token_expires_at = 24.hours.from_now

    notice_key = AccountMailOutbox.enabled? ? "flash.registrations.instructions_queued" : "flash.registrations.instructions_sent"
    if User.exists?(email_address: @user.email_address)
      return redirect_to new_session_path, notice: t(notice_key)
    end

    if AccountMailOutbox.enabled?
      return redirect_to new_session_path, notice: t(notice_key) if AccountMailOutbox.register(user: @user, token:)

      return render :new, status: :unprocessable_entity
    end

    if @user.save
      AccountEmailDelivery.reserve!(user: @user, purpose: "email_verification")
      AccountMailer.email_verification(@user, token).deliver_later
      redirect_to new_session_path, notice: t("flash.registrations.instructions_sent")
    else
      render :new, status: :unprocessable_entity
    end
  rescue ActiveRecord::RecordNotUnique
    redirect_to new_session_path, notice: t(notice_key)
  end

  private
    def registration_params
      params.require(:registration).permit(:email_address, :password, :password_confirmation)
    end
end

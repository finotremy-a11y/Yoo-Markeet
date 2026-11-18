class AccountsController < ApplicationController
  def show
    @user = Current.user
    authorize @user
    @webauthn_credentials = @user.webauthn_credentials.order(:created_at)
  end

  def update
    @user = Current.user
    authorize @user
    attributes = account_params
    password_change = attributes[:new_password].present? || attributes[:new_password_confirmation].present?

    if password_change && !@user.authenticate(attributes[:current_password])
      @user.errors.add(:base, :invalid, message: t("flash.accounts.current_password_invalid"))
      return render :show, status: :unprocessable_entity
    end

    promotional_enabled = ActiveModel::Type::Boolean.new.cast(attributes[:promotional_emails_enabled]) if attributes.key?(:promotional_emails_enabled)
    if password_change
      @user.password = attributes[:new_password]
      @user.password_confirmation = attributes[:new_password_confirmation]
    end

    begin
      User.transaction do
        @user.save!
        if password_change
          ServiceNotificationEvent.record_account!(user: @user, kind: "password_changed",
            event_key: "password_change:#{SecureRandom.uuid}")
        end
        if attributes.key?(:promotional_emails_enabled)
          NotificationPreferences.update!(actor: @user, category: "promotions", channel: "email", enabled: promotional_enabled)
        end
      end
      if password_change
        @user.sessions.destroy_all
        cookies.delete(:session_id)
        redirect_to new_session_path, notice: t("flash.accounts.password_changed")
      else
        redirect_to account_path, notice: t("flash.accounts.updated")
      end
    rescue NotificationPreferences::InvalidPreference
      @user.errors.add(:promotional_emails_enabled, :invalid)
      @webauthn_credentials = @user.webauthn_credentials.order(:created_at)
      render :show, status: :unprocessable_entity
    rescue ActiveRecord::RecordInvalid => error
      raise unless error.record == @user

      @webauthn_credentials = @user.webauthn_credentials.order(:created_at)
      render :show, status: :unprocessable_entity
    end
  end

  def destroy
    @user = Current.user
    authorize @user
    result = AccountClosure.call(user: @user, password: params[:current_password])

    if result == :closed
      cookies.delete(:session_id)
      redirect_to root_path, notice: t("flash.accounts.closed")
    elsif result == :invalid_password
      redirect_to account_path, alert: t("flash.accounts.current_password_invalid")
    elsif result == :seller_application_pending
      redirect_to account_path, alert: t("flash.accounts.seller_application_closure_blocked")
    elsif result == :orders_pending
      redirect_to account_path, alert: t("flash.accounts.orders_pending")
    elsif result == :group_role_pending
      redirect_to account_path, alert: t("flash.accounts.group_role_pending")
    else
      redirect_to account_path, alert: t("flash.accounts.closure_not_allowed")
    end
  end

  private
    def account_params
      params.require(:account).permit(
        :promotional_emails_enabled,
        :current_password,
        :new_password,
        :new_password_confirmation
      )
    end
end

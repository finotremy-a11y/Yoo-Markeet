class PhoneContactsController < ApplicationController
  rate_limit to: 5, within: 15.minutes, only: :update,
    with: -> { redirect_to phone_contact_path, alert: I18n.t("flash.rate_limited") }

  def show
    load_contact
    authorize @phone_contact
    response.headers["Cache-Control"] = "private, no-store"
  end

  def update
    load_contact
    authorize @phone_contact
    value = params.require(:phone_contact).permit(:phone_number)
    PhoneContacts.update!(actor: Current.user, phone_number: value[:phone_number])
    redirect_to phone_contact_path, notice: t("phone_contacts.updated")
  rescue PhoneContacts::EncryptionUnavailable
    flash.now[:alert] = t("phone_contacts.encryption_unavailable")
    response.headers["Cache-Control"] = "private, no-store"
    render :show, status: :service_unavailable
  rescue ActiveRecord::RecordInvalid, ActionController::ParameterMissing
    flash.now[:alert] = t("phone_contacts.invalid")
    response.headers["Cache-Control"] = "private, no-store"
    render :show, status: :unprocessable_entity
  end

  private
    def load_contact
      @phone_contact = UserPhoneContact.find_by(user_id: Current.user.id) || UserPhoneContact.new(user: Current.user)
    end
end

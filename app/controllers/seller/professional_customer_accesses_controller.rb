module Seller
  class ProfessionalCustomerAccessesController < ProfessionalRecordsController
    def create
      values = params.require(:professional_customer_access)
      account = values[:account_email]
      account = User.find_by(email_address: account.strip.downcase, account_closed_at: nil) if account.is_a?(String)
      access = @customer.professional_customer_accesses.find_or_initialize_by(user: account.is_a?(User) ? account : nil)
      access.shop = @shop
      authorize access
      unless account.is_a?(User) && account.email_verified?
        redirect_to seller_professional_customer_path(@customer), alert: t("professionals.verified_account_required")
        return
      end
      access.assign_attributes(values.permit(*ProfessionalCustomerAccess::PERMISSIONS))
      access.revoked_at = nil
      if access.save
        redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
      else
        redirect_to seller_professional_customer_path(@customer), alert: access.errors.full_messages.to_sentence
      end
    end

    def update
      access = policy_scope(ProfessionalCustomerAccess).where(professional_customer: @customer).find(params[:id])
      authorize access
      access.update!(revoked_at: Time.current)
      redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
    end
  end
end

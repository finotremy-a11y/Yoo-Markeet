module Seller
  class ProfessionalContactsController < ProfessionalRecordsController
    def create
      contact = @customer.professional_contacts.build(contact_params.merge(shop: @shop))
      authorize contact
      if contact.save
        redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
      else
        redirect_to seller_professional_customer_path(@customer), alert: contact.errors.full_messages.to_sentence
      end
    end

    def update
      contact = policy_scope(ProfessionalContact).where(professional_customer: @customer).find(params[:id])
      authorize contact
      contact.update!(archived_at: Time.current)
      redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
    end

    private
      def contact_params
        params.require(:professional_contact).permit(:name, :email_address, :phone, functions: [])
      end
  end
end

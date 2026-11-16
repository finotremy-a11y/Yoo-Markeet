module Seller
  class ProfessionalAddressesController < ProfessionalRecordsController
    def create
      address = @customer.professional_addresses.build(address_params.merge(shop: @shop))
      authorize address
      if address.save
        redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
      else
        redirect_to seller_professional_customer_path(@customer), alert: address.errors.full_messages.to_sentence
      end
    end

    def update
      address = policy_scope(ProfessionalAddress).where(professional_customer: @customer).find(params[:id])
      authorize address
      address.update!(archived_at: Time.current)
      redirect_to seller_professional_customer_path(@customer), notice: t("professionals.saved")
    end

    private
      def address_params
        params.require(:professional_address).permit(:purpose, :address, :instructions)
      end
  end
end

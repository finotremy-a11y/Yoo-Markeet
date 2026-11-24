module Seller
  class ProfessionalRecordsController < BaseController
    around_action :with_customer
    rate_limit to: 15, within: 3.minutes, only: %i[create update], with: -> { redirect_to seller_professional_customers_path, alert: t("flash.rate_limited") }

    private
      def with_customer(&block)
        with_locked_seller_shop do
          @customer = policy_scope(ProfessionalCustomer).find(params[:professional_customer_id])
          block.call
        end
      end
  end
end

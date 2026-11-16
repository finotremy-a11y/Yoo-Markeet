module Seller
  class ProfessionalRecordsController < ApplicationController
    around_action :with_customer
    rate_limit to: 15, within: 3.minutes, only: %i[create update], with: -> { redirect_to seller_professional_customers_path, alert: t("flash.rate_limited") }

    private
      def with_customer
        @shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        @shop.with_lock do
          authorize @shop, :update?
          ActsAsTenant.with_tenant(@shop) do
            @customer = policy_scope(ProfessionalCustomer).find(params[:professional_customer_id])
            yield
          end
        end
      end
  end
end

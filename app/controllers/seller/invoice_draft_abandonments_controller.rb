module Seller
  class InvoiceDraftAbandonmentsController < ApplicationController
    around_action :with_shop
    rate_limit to: 15, within: 3.minutes, only: :create, with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }

    def create
      draft = policy_scope(InvoiceDraft).find(params[:invoice_draft_id])
      authorize draft, :update?
      InvoiceDraftWorkflow.abandon!(actor: Current.user, draft_id: draft.id)
      redirect_to invoice_draft_path(draft), notice: t("invoicing.abandoned")
    end

    private
      def with_shop
        shop = Current.user.shop || raise(ActiveRecord::RecordNotFound)
        ActsAsTenant.with_tenant(shop) { yield }
      end
  end
end

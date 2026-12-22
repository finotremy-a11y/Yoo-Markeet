class BillingB2cCustomerDocumentsController < ApplicationController
  around_action :without_tenant
  before_action :require_test_document

  def invoice
    deliver_document(:invoice)
  end

  def credit
    deliver_document(:credit)
  end

  private
    def deliver_document(kind)
      order = policy_scope(Order).select(:id, :shop_id, :user_id).find(params[:order_id])
      authorize order, :show?
      credit_id = Integer(params[:id], exception: false) if kind == :credit
      bytes = BillingB2cCustomerDocuments.read!(actor: Current.user, order_id: order.id, kind:, credit_id:)
      response.headers["Cache-Control"] = "private, no-store"
      send_data bytes, type: "application/pdf", disposition: "attachment",
        filename: kind == :invoice ? "facture-TEST.pdf" : "avoir-TEST.pdf"
    rescue BillingDocumentFileArchive::InvalidFile, BillingDocumentFileArchive::IntegrityError,
        BillingDocumentFileArchive::MissingFile, BillingB2cCreditWorkflow::Invalid
      render plain: t("invoicing.billing_storage_unavailable"), status: :service_unavailable
    end

    def document_kind
      action_name == "invoice" ? :invoice : :credit
    end

    def require_test_document
      head :not_found unless BillingB2cCustomerDocuments.available?(document_kind)
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

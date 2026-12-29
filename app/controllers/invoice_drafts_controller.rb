class InvoiceDraftsController < ApplicationController
  around_action :without_tenant
  around_action :with_shop_read_context, only: :index, if: -> { params[:seller_view].present? }

  def index
    drafts = policy_scope(InvoiceDraft)
    if params[:seller_view].present?
      access = ShopAccess.resolve(user: Current.user)
      raise ActiveRecord::RecordNotFound unless params[:seller_view] == "1" &&
        Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && access&.allows?("invoice_drafts")

      BillingIsolatedSchemaGuard.verify!
      @seller_test_view = true
      customer = params[:customer]
      month = params[:month]
      raise ActionController::BadRequest unless customer.nil? || (customer.is_a?(String) && customer.length <= 200)
      raise ActionController::BadRequest unless month.nil? ||
        (month.is_a?(String) && (month.empty? || month.match?(/\A[1-9]\d{3}-(?:0[1-9]|1[0-2])\z/)))

      @customer_filter = customer&.strip.presence
      @month_filter = month.presence

      drafts = drafts.where(shop_id: access.shop.id)
      if @customer_filter
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@customer_filter)}%"
        drafts = drafts.joins(:professional_customer).where("professional_customers.name ILIKE ?", pattern)
      end
      drafts = drafts.where(month: Date.strptime("#{@month_filter}-01", "%Y-%m-%d")) if @month_filter
    end
    @pagy, @drafts = pagy(:offset, drafts.includes(:professional_customer).order(created_at: :desc, id: :desc))
    response.headers["Cache-Control"] = "no-store"
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    Rails.logger.warn("Invoice draft test list unavailable: #{error.class}")
    render plain: t("invoicing.list_test_unavailable"), status: :service_unavailable
  end

  def show
    load_draft
    InvoiceDraftAccessLock.read(draft: @draft) do
      pundit_reset!
      load_draft
      @versions_pagy, @versions = pagy(:offset, @draft.invoice_draft_versions.order(number: :desc), page_key: "versions_page")
      sources = @draft.delivery_notes
      readable = InvoiceDraftReadableNotes.restrict(policy_scope(DeliveryNote), user: Current.user).where(id: sources.select(:id))
      @masked_sources = sources.where.not(id: readable.select(:id)).exists?
      @notes_pagy, @notes = pagy(:offset, readable.order(:id), page_key: "notes_page")
      @events_pagy, @events = pagy(:offset, @draft.invoice_draft_events.order(:id), page_key: "events_page")
      if BillingFeature.enabled?
        invoices = BillingDocument.where(kind: "invoice", invoice_draft_id: @draft.id).select(:id)
        @credits_pagy, @credits = pagy(:offset, policy_scope(BillingDocument)
          .where(kind: "credit", original_invoice_id: invoices).order(:id), page_key: "credits_page")
        access = Current.shop_access
        if access&.shop&.id == @draft.shop_id &&
            (access.owner? || (access.staff? && access.allows?("invoice_drafts")))
          if test_original_available?
            files = BillingDocumentFile.where(shop_id: @draft.shop_id, kind: "definitive_original_pdf")
              .select(:billing_document_id)
            @test_invoice = policy_scope(BillingDocument).where(kind: "invoice", invoice_draft_id: @draft.id, id: files).first
            @test_preview_available = @draft.generated? && !@test_invoice &&
              BillingDocumentPolicy.new(Current.user, @draft).issue?
          end
        end
      end
      response.headers["Cache-Control"] = "no-store"
      render :show
    end
  end

  private
    def test_original_available?
      return false unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
        ENV["BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"] == "1" && ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] == "1"

      BillingOriginalIssuanceWorkflow.require_enabled!
      true
    rescue BillingOriginalIssuanceWorkflow::Unavailable
      Rails.logger.warn("Billing test original unavailable: isolated database guard rejected")
      false
    end

    def load_draft
      @draft = policy_scope(InvoiceDraft).includes(:shop, :professional_customer).find(params[:id])
      authorize @draft
    end

    def without_tenant(&block)
      ActsAsTenant.without_tenant(&block)
    end
end

module Seller
  class InvoiceDraftsController < BaseController
    around_action :with_customer
    rate_limit to: 15, within: 3.minutes, only: :create, with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }

    def new
      authorize InvoiceDraft.new(shop: @shop)
      @month = params[:month].presence || Time.current.in_time_zone("Paris").strftime("%Y-%m")
      unless @month.is_a?(String) && @month.match?(/\A[1-9]\d{3}-(?:0[1-9]|1[0-2])\z/)
        redirect_to seller_professional_customer_path(@customer), alert: t("invoicing.invalid_selection")
        return
      end
      date = Date.strptime("#{@month}-01", "%Y-%m-%d")
      start_at, end_at = InvoiceDraft.month_bounds(date)
      selected = InvoiceDraftDelivery.where(released_at: nil).select(:delivery_note_id)
      readable = InvoiceDraftReadableNotes.restrict(policy_scope(DeliveryNote), user: Current.user)
      @pagy, @notes = pagy(:offset, readable.where(professional_customer_id: @customer.id, anonymized_at: nil,
        delivered_at: start_at...end_at).where.not(id: selected).order(:delivered_at, :id))
    end

    def create
      authorize InvoiceDraft.new(shop: @shop)
      values = params.require(:invoice_draft).permit(:month, :preparation_key, :all_available, delivery_note_ids: [])
      all_available = values[:all_available] == "1"
      ids = values[:delivery_note_ids] || []
      unless ids.is_a?(Array) && ids.all? { |id| id.is_a?(String) && id.match?(/\A[1-9]\d*\z/) }
        raise InvoiceDraftWorkflow::InvalidSelection
      end
      draft = InvoiceDraftWorkflow.prepare!(actor: Current.user, customer_id: @customer.id,
        month: values[:month], note_ids: ids.map { |id| Integer(id) }, key: values[:preparation_key], all_available: all_available)
      redirect_to invoice_draft_path(draft), notice: t("invoicing.prepared")
    rescue InvoiceDraftWorkflow::InvalidSelection
      redirect_to new_seller_professional_customer_invoice_draft_path(@customer), alert: t("invoicing.invalid_selection")
    rescue InvoiceDraftWorkflow::AlreadyIncluded
      redirect_to new_seller_professional_customer_invoice_draft_path(@customer), alert: t("invoicing.already_included")
    end

    private
      def with_customer
        with_locked_seller_shop do
          @customer = policy_scope(ProfessionalCustomer).find(params[:professional_customer_id])
          InvoiceDraftAccessLock.lock_customer!(shop_id: @shop.id, customer_id: @customer.id, user_id: Current.user.id)
          response.headers["Cache-Control"] = "no-store"
          yield
        end
      end
  end
end

module Seller
  class InvoiceDraftsController < BaseController
    around_action :with_customer
    rate_limit to: 15, within: 3.minutes, only: :create, unless: :selection_navigation?,
      with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }
    rate_limit to: 60, within: 3.minutes, only: :create, if: :selection_navigation?, name: "selection-navigation",
      with: -> { redirect_to invoice_drafts_path, alert: t("flash.rate_limited") }

    def new
      authorize InvoiceDraft.new(shop: @shop)
      load_selection!(month: params[:month].presence || Time.current.in_time_zone("Paris").strftime("%Y-%m"), ids: [])
    rescue InvoiceDraftWorkflow::InvalidSelection
      redirect_to seller_professional_customer_path(@customer), alert: t("invoicing.invalid_selection")
    end

    def create
      authorize InvoiceDraft.new(shop: @shop)
      input = params.require(:invoice_draft)
      values = input.permit(:month, :preparation_key, :all_available, :target_page, :current_page,
        :remove_id, :preview_month, :reviewed, delivery_note_ids: [], reviewed_note_ids: [])
      all_available = values[:all_available] == "1"
      ids = input[:delivery_note_ids] || []
      unless ids.is_a?(Array) && ids.all? { |id| valid_identifier?(id) } && ids.uniq.size == ids.size
        raise InvoiceDraftWorkflow::InvalidSelection
      end
      ids = ids.map { |id| Integer(id) }
      if selection_navigation?
        if values[:preview_month] == "1"
          raise InvoiceDraftWorkflow::InvalidSelection if all_available || ids.any? ||
            values[:target_page].present? || values[:remove_id].present?

          load_month_preview!(month: values[:month])
          render :new
          return
        end
        raise InvoiceDraftWorkflow::InvalidSelection if all_available ||
          values[:target_page].present? == values[:remove_id].present?

        page = values[:target_page].presence || values[:current_page]
        raise InvoiceDraftWorkflow::InvalidSelection unless valid_identifier?(page)

        remove_id = values[:remove_id]
        raise InvoiceDraftWorkflow::InvalidSelection if remove_id.present? && !valid_identifier?(remove_id)

        remove_id = Integer(remove_id) if remove_id.present?
        ids.delete(remove_id) if remove_id
        load_selection!(month: values[:month], ids:, page: Integer(page), remove_id:)
        render :new
        return
      end
      if values[:reviewed] == "1"
        reviewed = input[:reviewed_note_ids] || []
        raise InvoiceDraftWorkflow::InvalidSelection unless reviewed.is_a?(Array) &&
          reviewed.all? { |id| valid_identifier?(id) } && reviewed.uniq.size == reviewed.size

        if reviewed.map { |id| Integer(id) }.sort != ids.sort
          load_selection!(month: values[:month], ids:)
          flash.now[:notice] = t("invoicing.selection_updated_review")
          render :new
          return
        end
      end
      raise InvoiceDraftWorkflow::InvalidSelection if all_available && values[:reviewed] != "1" && ids.any?

      draft = InvoiceDraftWorkflow.prepare!(actor: Current.user, customer_id: @customer.id,
        month: values[:month], note_ids: all_available ? [] : ids, key: values[:preparation_key],
        all_available: all_available, expected_note_ids: all_available && values[:reviewed] == "1" ? ids : nil)
      redirect_to invoice_draft_path(draft), notice: t("invoicing.prepared")
    rescue InvoiceDraftWorkflow::InvalidSource => error
      redirect_to new_seller_professional_customer_invoice_draft_path(@customer, month: values[:month]),
        alert: t("invoicing.source_errors.#{error.reason}")
    rescue InvoiceDraftWorkflow::InvalidSelection
      redirect_to new_seller_professional_customer_invoice_draft_path(@customer), alert: t("invoicing.invalid_selection")
    rescue InvoiceDraftWorkflow::AlreadyIncluded
      redirect_to new_seller_professional_customer_invoice_draft_path(@customer), alert: t("invoicing.already_included")
    end

    private
      def selection_navigation?
        values = params[:invoice_draft]
        values.is_a?(ActionController::Parameters) &&
          (values[:target_page].present? || values[:remove_id].present? || values[:preview_month].present?)
      end

      def valid_identifier?(value)
        value.is_a?(String) && value.length <= 19 && value.match?(/\A[1-9]\d*\z/) &&
          Integer(value) <= 9_223_372_036_854_775_807
      end

      def load_selection!(month:, ids:, page: nil, remove_id: nil)
        raise InvoiceDraftWorkflow::InvalidSelection unless month.is_a?(String) && month.match?(/\A[1-9]\d{3}-(?:0[1-9]|1[0-2])\z/)

        @month = month
        date = Date.strptime("#{@month}-01", "%Y-%m-%d")
        readable = InvoiceDraftReadableNotes.restrict(policy_scope(DeliveryNote), user: Current.user)
        sources = InvoiceDraftWorkflow.sources_for_month(
          readable.where(shop_id: @shop.id, professional_customer_id: @customer.id, anonymized_at: nil), date:
        ).order(:delivered_at, :id).preload(order: :order_items)
        raise InvoiceDraftWorkflow::InvalidSelection if remove_id && !sources.where(id: remove_id).exists?

        @selected_notes = sources.where(id: ids).to_a
        raise InvoiceDraftWorkflow::InvalidSelection unless @selected_notes.size == ids.size

        @selected_ids = ids
        @pagy, @notes = pagy(:offset, sources, page: page)
        raise InvoiceDraftWorkflow::InvalidSelection if page && page > @pagy.pages

        notes = (@notes.to_a + @selected_notes).uniq(&:id)
        note_ids = notes.map(&:id)
        reserved = InvoiceDraftDelivery.where(delivery_note_id: note_ids, released_at: nil).pluck(:delivery_note_id)
        unbilled = BilledDeliveryNotes.exclude(readable.where(id: note_ids), shop_id: @shop.id).pluck(:id)
        @note_reasons = notes.to_h do |note|
          reasons = InvoiceDraftSourceCheck.note_reasons(note)
          reasons << :already_selected if reserved.include?(note.id)
          reasons << :already_billed unless unbilled.include?(note.id)
          [ note.id, reasons ]
        end
        @selection_summary = InvoiceDraftSelectionSummary.call(notes: @selected_notes, reasons: @note_reasons)
      end

      def load_month_preview!(month:)
        load_selection!(month:, ids: [])
        date = Date.strptime("#{@month}-01", "%Y-%m-%d")
        available = InvoiceDraftWorkflow.sources_for_month(
          DeliveryNote.where(shop_id: @shop.id, professional_customer_id: @customer.id, anonymized_at: nil), date:
        )
        available = BilledDeliveryNotes.exclude(available, shop_id: @shop.id)
        available = available.where.not(id: InvoiceDraftDelivery.where(released_at: nil).select(:delivery_note_id))
        ids = available.pluck(:id)
        readable = InvoiceDraftReadableNotes.restrict(policy_scope(DeliveryNote), user: Current.user)
        raise InvoiceDraftWorkflow::InvalidSelection unless readable.where(id: ids).pluck(:id).sort == ids.sort

        load_selection!(month:, ids:)
        eligible = @selected_notes.reject { |note| @note_reasons.fetch(note.id).any? }
        @selected_notes = eligible
        @selected_ids = eligible.map(&:id)
        @selection_summary = InvoiceDraftSelectionSummary.call(notes: eligible, reasons: @note_reasons)
        @month_preview = true
      end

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

class OrderWorkflow
  class InvalidTransition < StandardError; end
  class InvalidOperation < StandardError; end
  class FiscalConfirmationRefreshRequired < InvalidOperation; end
  class InconsistentReservation < StandardError; end
  class ConsentRequired < InvalidTransition; end

  SELLER_ACTIONS = %w[accept prepare mark_ready dispatch deliver refuse accept_cancellation deny_cancellation mark_paid correct_payment propose_price_change propose_fulfillment_change withdraw_fulfillment_change report_fulfillment_incident].freeze
  BUYER_ACTIONS = %w[request_cancellation accept_price_change deny_price_change accept_fulfillment_change deny_fulfillment_change].freeze
  REFUSAL_REASONS = %w[insufficient_stock unavailable price_catalog preparation_fulfillment other].freeze
  SELLER_EVENT_ROUTE = "POST /seller/orders/:order_id/events(.:format)"

  def self.call(order_id:, actor:, action:, idempotency_key:, reason_code: nil, reason: nil, cancellation_request_id: nil,
      final_fulfillment_at: nil, final_fulfillment: nil, order_item_id: nil, new_unit_price_cents: nil, price_proposal_id: nil,
      new_price_fiscal_attributes: nil, target_slot_id: nil, fulfillment_proposal_id: nil, fiscal_confirmation_digest: nil)
    new(order_id, actor, action, idempotency_key, reason_code, reason, cancellation_request_id,
      final_fulfillment_at, final_fulfillment, order_item_id, new_unit_price_cents, price_proposal_id,
      new_price_fiscal_attributes, target_slot_id, fulfillment_proposal_id, fiscal_confirmation_digest).call
  end

  def initialize(order_id, actor, action, key, reason_code, reason, request_id, fulfillment_at, fulfillment,
      item_id, new_price, proposal_id, new_price_fiscal_attributes, target_slot_id, fulfillment_proposal_id,
      fiscal_confirmation_digest)
    @order_id, @actor, @action, @key = order_id, actor, action, key
    @reason_code, @reason, @request_id = reason_code, reason, request_id
    @fulfillment_at, @fulfillment = fulfillment_at, fulfillment
    @item_id, @new_price, @proposal_id = item_id, new_price, proposal_id
    @new_price_fiscal_attributes = new_price_fiscal_attributes
    @target_slot_id, @fulfillment_proposal_id = target_slot_id, fulfillment_proposal_id
    @fiscal_confirmation_digest = fiscal_confirmation_digest
  end

  def call
    validate_operation!
    Order.transaction(requires_new: true) do
      authorize!
      existing = @order.order_events.find_by(idempotency_key: @key)
      if existing
        unless existing.actor_id == @actor.id && existing.actor_role == @role &&
            existing.operation.except("fiscal_confirmation") == operation
          raise InvalidOperation, "Idempotency key reused for a different operation"
        end
        next existing
      end

      previous_status = @order.status
      request = perform_action!
      event = @order.order_events.create!(
        shop: @shop, actor: @actor, session_id: @session.id, actor_role: @role,
        action: @action, from_status: previous_status, to_status: @order.status,
        order_cancellation_request: request, order_price_proposal: @price_proposal,
        order_fulfillment_proposal: @fulfillment_proposal, reason_code: @reason_code, reason: @reason,
        idempotency_key: @key, operation: operation.merge(@accepted_fiscal_confirmation ?
          { "fiscal_confirmation" => @accepted_fiscal_confirmation } : {})
      )
      OrderPaymentRecord.capture!(event)
      DeliveryNote.capture!(event)
      if @order.group_delivery_id && %w[refuse accept_cancellation deliver].include?(@action)
        GroupDeliveryWorkflow.cohort_changed!(@order.group_delivery, actor: @actor)
      end
      event
    end
  end

  private
    def validate_operation!
      unless @action.is_a?(String) && (SELLER_ACTIONS + BUYER_ACTIONS).include?(@action) &&
          @key.is_a?(String) && @key.present? && @key.length <= 128
        raise InvalidOperation
      end
      raise InvalidOperation unless @reason.nil? || @reason.is_a?(String)
      @reason = @reason&.strip.presence
      raise InvalidOperation if @reason && @reason.length > 2000

      if @action == "refuse"
        raise InvalidOperation unless REFUSAL_REASONS.include?(@reason_code)
        raise InvalidOperation if @reason && @reason_code != "other"
      elsif %w[deny_cancellation correct_payment propose_fulfillment_change report_fulfillment_incident].include?(@action)
        raise InvalidOperation unless @reason.present? && @reason_code.nil?
      else
        raise InvalidOperation if @reason || @reason_code
      end
      if %w[accept_cancellation deny_cancellation].include?(@action)
        raise InvalidOperation unless @request_id.is_a?(Integer) && @request_id.positive?
      elsif @request_id
        raise InvalidOperation
      end
      if %w[accept propose_fulfillment_change].include?(@action)
        unless (@action == "accept" ? @fulfillment.is_a?(Hash) : @fulfillment.nil?) && @fulfillment_at.is_a?(String) &&
            @fulfillment_at.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?(?:Z|[+-]\d{2}:\d{2})\z/)
          raise InvalidOperation
        end
        begin
          @fulfillment_at = Time.iso8601(@fulfillment_at).utc.iso8601(6)
        rescue ArgumentError, FiscalTtcConversion::Unreconstructible
          raise InvalidOperation
        end
        @fulfillment = @fulfillment&.deep_dup
      elsif @fulfillment_at || @fulfillment
        raise InvalidOperation
      end
      if @action == "propose_price_change"
        raise InvalidOperation unless @item_id.is_a?(Integer) && @item_id.positive? &&
          @new_price.is_a?(Integer) && @new_price.between?(0, ProductPricing::MAX_PRICE_CENTS) && @proposal_id.nil?
        unless @new_price_fiscal_attributes.nil? || @new_price_fiscal_attributes.is_a?(Hash)
          raise InvalidOperation
        end
      elsif %w[accept_price_change deny_price_change].include?(@action)
        raise InvalidOperation unless @proposal_id.is_a?(Integer) && @proposal_id.positive? && @item_id.nil? &&
          @new_price.nil? && @new_price_fiscal_attributes.nil?
      elsif @item_id || @new_price || @proposal_id || @new_price_fiscal_attributes
        raise InvalidOperation
      end
      if @action == "propose_fulfillment_change"
        raise InvalidOperation unless @target_slot_id.is_a?(Integer) && @target_slot_id.positive? && @fulfillment_proposal_id.nil?
      elsif %w[accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change].include?(@action)
        raise InvalidOperation unless @fulfillment_proposal_id.is_a?(Integer) && @fulfillment_proposal_id.positive? && @target_slot_id.nil?
      elsif @target_slot_id || @fulfillment_proposal_id
        raise InvalidOperation
      end
    end

    def operation
      result = { "action" => @action, "reason_code" => @reason_code, "reason" => @reason, "cancellation_request_id" => @request_id }
      if @action == "accept"
        result["final_fulfillment_at"] = @fulfillment_at
        result["final_fulfillment"] = @fulfillment
      elsif %w[mark_paid correct_payment].include?(@action)
        result["from_payment_status"] = @action == "mark_paid" ? "pending" : "paid"
        result["to_payment_status"] = @action == "mark_paid" ? "paid" : "pending"
      elsif @action == "propose_price_change"
        result["order_item_id"] = @item_id
        result["new_unit_price_cents"] = @new_price
        result["new_price_fiscal_attributes"] = @new_price_fiscal_attributes&.each_with_object({}) do |(key, value), attributes|
          attributes[key.to_s] = value.is_a?(BigDecimal) ? value.to_s("F") : value
        end
      elsif %w[accept_price_change deny_price_change].include?(@action)
        result["price_proposal_id"] = @proposal_id
        result["fiscal_confirmation_digest"] = @fiscal_confirmation_digest if @fiscal_confirmation_digest
      elsif @action == "propose_fulfillment_change"
        result["target_slot_id"] = @target_slot_id
        result["final_fulfillment_at"] = @fulfillment_at
      elsif %w[accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change].include?(@action)
        result["fulfillment_proposal_id"] = @fulfillment_proposal_id
      end
      result
    end

    def authorize!
      tenant = ActsAsTenant.current_tenant
      raise Pundit::NotAuthorizedError unless @actor&.id && tenant && Current.session&.user_id == @actor.id

      @actor = User.lock("FOR NO KEY UPDATE").find_by(id: @actor.id)
      @session = Session.lock.find_by(id: Current.session.id, user_id: @actor&.id)
      raise Pundit::NotAuthorizedError unless @actor&.active? && valid_session?

      @shop = Shop.lock.find_by(id: tenant.id)
      candidate = Order.find_by(id: @order_id)
      if candidate&.group_delivery_id
        Group.lock.find(candidate.group_id)
        WeeklyOffer.lock.find(candidate.weekly_offer_id)
        GroupDelivery.lock.find(candidate.group_delivery_id)
      end
      @order = Order.lock.find_by(id: @order_id)
      raise Pundit::NotAuthorizedError unless @shop && @order && @order.shop_id == @shop.id && @order.anonymized_at.nil?

      if BUYER_ACTIONS.include?(@action)
        @role = "buyer"
        raise Pundit::NotAuthorizedError unless @order.user_id == @actor.id && @actor.may_perform?(:order)
      else
        @role = "seller"
        owner = @actor.seller? && @shop.user_id == @actor.id && @shop.closed_at.nil?
        permission = AccessRegistry.entries.fetch(SELLER_EVENT_ROUTE).action_permission_for(@action)
        collaborator = permission && ShopAccess.staff_allows?(user: @actor, shop: @shop, permission:)
        raise Pundit::NotAuthorizedError unless owner || collaborator
      end
    end

    def valid_session?
      return false unless @session

      ShopSelection.verify_locked_context!(@session)
      now = Time.current
      if @actor.platform_admin?
        @session.created_at > now - Session::ADMIN_MAX_AGE &&
          (@session.last_activity_at || @session.created_at) > now - Session::ADMIN_IDLE_TIMEOUT &&
          @session.mfa_verified_at.present?
      else
        @session.created_at > now - Session::ORDINARY_MAX_AGE
      end
    end

    def perform_action!
      if @action == "propose_fulfillment_change"
        @fulfillment_proposal = OrderFulfillmentChange.new(@order).propose!(
          target_slot_id: @target_slot_id, final_at: Time.iso8601(@fulfillment_at), reason: @reason)
        return nil
      end
      if %w[accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change].include?(@action)
        decision = { "accept_fulfillment_change" => "accepted", "deny_fulfillment_change" => "denied",
          "withdraw_fulfillment_change" => "withdrawn" }.fetch(@action)
        @fulfillment_proposal = OrderFulfillmentChange.new(@order).resolve!(
          proposal_id: @fulfillment_proposal_id, decision: decision)
        return nil
      end
      if @action == "report_fulfillment_incident"
        raise InvalidTransition if Order::TERMINAL_STATUSES.include?(@order.status)

        return nil
      end
      return propose_price_change! if @action == "propose_price_change"
      return resolve_price_change! if %w[accept_price_change deny_price_change].include?(@action)

      if %w[mark_paid correct_payment].include?(@action)
        expected = @action == "mark_paid" ? "pending" : "paid"
        raise InvalidTransition unless @order.payment_status == expected
        raise InvalidTransition if @action == "mark_paid" && pending_price_proposal

        @order.send(:apply_payment_status!, @action == "mark_paid" ? "paid" : "pending")
        return nil
      end

      if @action == "request_cancellation"
        raise InvalidTransition unless Order::TERMINAL_STATUSES.exclude?(@order.status)
        raise InvalidTransition if pending_request

        return @order.order_cancellation_requests.create!(shop: @shop, requested_by: @actor)
      end

      if %w[accept_cancellation deny_cancellation].include?(@action)
        request = @order.order_cancellation_requests.lock.find_by(id: @request_id, status: "pending")
        raise InvalidTransition unless request && Order::TERMINAL_STATUSES.exclude?(@order.status)

        if @action == "accept_cancellation"
          apply_stock!("released")
          transition!(:cancel)
          pending_price_proposal&.send(:resolve!, "voided")
          pending_fulfillment_proposal&.send(:resolve!, "voided")
          request.send(:resolve!, "accepted")
        else
          request.send(:resolve!, "denied")
        end
        return request
      end

      event = @action.to_sym
      raise InvalidTransition unless @order.aasm.may_fire_event?(event)
      mode = @order.effective_fulfillment.dig("point", "mode")
      raise InvalidTransition if @action == "mark_ready" && mode != "pickup"
      raise InvalidTransition if @action == "dispatch" && mode != "delivery"
      raise InvalidTransition if @action == "deliver" && pending_request
      raise InvalidTransition if @action == "accept" && pending_price_proposal
      verify_fulfillment! if @action == "accept"

      request = pending_request if @action == "refuse"
      apply_stock!("allocated") if @action == "accept"
      apply_stock!("fulfilled") if @action == "deliver"
      apply_stock!("released") if @action == "refuse"
      transition!(event)
      pending_price_proposal&.send(:resolve!, "voided") if @action == "refuse"
      pending_fulfillment_proposal&.send(:resolve!, "voided") if %w[refuse deliver].include?(@action)
      request&.send(:resolve!, "closed_by_refusal")
      request
    end

    def pending_price_proposal
      @order.order_price_proposals.lock.find_by(status: "pending")
    end

    def pending_fulfillment_proposal
      @order.order_fulfillment_proposals.lock.find_by(status: "pending")
    end

    def propose_price_change!
      raise InvalidTransition unless @order.submitted? && @order.payment_status == "pending" && !pending_request && !pending_price_proposal

      item = @order.order_items.lock.find_by(id: @item_id)
      raise InvalidOperation unless item && item.unit_price_cents != @new_price

      new_price_rule = nil
      new_line_total = ProductPricing.line_total_cents(price_cents: @new_price, quantity: item.quantity)
      fiscal_snapshot = item.price_rule["fiscal"]
      if item.price_basis.present? || fiscal_snapshot.present?
        raise InvalidOperation unless fiscal_snapshot.is_a?(Hash) && item.price_basis.in?(%w[ht ttc]) &&
          @new_price_fiscal_attributes.is_a?(Hash)

        begin
          fiscal = ProductPricing.fiscal_snapshot(price_cents: @new_price, price_basis: item.price_basis,
            gross_unit_ht_cents: @new_price_fiscal_attributes[:gross_unit_ht_cents],
            discount_unit_ht_cents: @new_price_fiscal_attributes[:discount_unit_ht_cents],
            discount_percent: @new_price_fiscal_attributes[:discount_percent],
            tax_rate_percent: item.tax_rate_percent, tax_treatment: item.tax_treatment,
            tax_legal_reference: item.tax_legal_reference)
          ProductPricing.fiscal_line_net_ht_cents(unit_price_cents: @new_price,
            line_total_cents: new_line_total, quantity: item.quantity, fiscal_snapshot: fiscal,
            tax_rate_percent: item.tax_rate_percent, tax_treatment: item.tax_treatment,
            tax_legal_reference: item.tax_legal_reference)
        rescue ArgumentError
          raise InvalidOperation
        end
        new_price_rule = item.price_rule.deep_dup
        new_price_rule["price_cents"] = @new_price
        new_price_rule["fiscal"] = fiscal
      elsif @new_price_fiscal_attributes
        raise InvalidOperation
      end

      confirmation = validate_revised_fiscal_summary!(item, @new_price, new_line_total, new_price_rule || item.price_rule)
      if confirmation
        new_price_rule = (new_price_rule || item.price_rule).deep_dup
        new_price_rule["fiscal_confirmation"] = confirmation
      end
      @price_proposal = @order.order_price_proposals.create!(
        shop: @shop, order_item: item, old_unit_price_cents: item.unit_price_cents,
        new_unit_price_cents: @new_price, old_line_total_cents: item.line_total_cents,
        new_line_total_cents: new_line_total,
        old_price_rule: item.price_rule, new_price_rule:
      )
      nil
    end

    def resolve_price_change!
      proposal = @order.order_price_proposals.lock.find_by(id: @proposal_id, status: "pending")
      raise InvalidTransition unless proposal && @order.submitted?
      @price_proposal = proposal
      if @action == "accept_price_change"
        raise InvalidTransition unless @order.payment_status == "pending" && !pending_request

        item = @order.order_items.lock.find(proposal.order_item_id)
        unless item.unit_price_cents == proposal.old_unit_price_cents && item.line_total_cents == proposal.old_line_total_cents
          raise InvalidTransition
        end
        product = Product.lock.find_by(id: item.product_id)
        reservation = StockReservation.lock.find_by(id: item.stock_reservation_id)
        unless product&.sellable? && product.unit_code == item.unit_code && product.order_quantity_valid?(item.quantity) && reservation &&
            reservation.product_id == item.product_id && reservation.actor_id == @order.user_id &&
            reservation.quantity == item.quantity && reservation.status == "reserved"
          raise InvalidTransition
        end
        summary = @order.summary.deep_dup
        data = summary.fetch("items").find { |entry| entry["product_id"] == item.product_id }
        unless data && data["unit_price_cents"] == item.unit_price_cents && data["line_total_cents"] == item.line_total_cents &&
            data["quantity"] == item.quantity.to_s("F") && data["price_rule"] == item.price_rule
          raise InvalidTransition
        end
        rule = proposal.new_price_rule&.deep_dup ||
          { "price_proposal_id" => proposal.id, "price_cents" => proposal.new_unit_price_cents }
        rule["price_proposal_id"] = proposal.id
        data["unit_price_cents"] = proposal.new_unit_price_cents
        data["line_total_cents"] = proposal.new_line_total_cents
        data["price_rule"] = rule
        subtotal = summary.fetch("items").sum { |entry| entry.fetch("line_total_cents") }
        summary["subtotal_cents"] = subtotal
        summary["total_cents"] = subtotal + @order.fee_cents
        begin
          FiscalAccountingReport.validate_commercial_summary!(summary:)
          if fiscal_confirmation_required?
            confirmation = FiscalAccountingReport.confirmation(summary:)
            stored = proposal.new_price_rule&.fetch("fiscal_confirmation", nil)
            unless stored == confirmation
              raise InvalidOperation, "Fiscal confirmation changed; a new proposal is required"
            end
            expected_digest = FiscalConfirmationDigest.call(confirmation: stored, proposal_id: proposal.id, order_id: @order.id)
            unless @fiscal_confirmation_digest.is_a?(String) &&
                @fiscal_confirmation_digest.bytesize == expected_digest.bytesize &&
                ActiveSupport::SecurityUtils.secure_compare(@fiscal_confirmation_digest, expected_digest)
              raise FiscalConfirmationRefreshRequired, "A new fiscal confirmation is required"
            end
            summary["fiscal_confirmation"] = confirmation
            @accepted_fiscal_confirmation = confirmation
          end
        rescue FiscalAccountingReport::Invalid => error
          raise InvalidOperation, error.message
        end
        item.send(:apply_price_revision!, proposal.new_unit_price_cents, proposal.new_line_total_cents, rule)
        @order.send(:apply_price_revision!, summary, subtotal)
        proposal.send(:resolve!, "accepted")
      else
        proposal.send(:resolve!, "denied")
      end
      nil
    end

    def validate_revised_fiscal_summary!(item, price, line_total, price_rule)
      summary = @order.summary.deep_dup
      data = summary.fetch("items").find { |entry| entry["product_id"] == item.product_id }
      raise InvalidOperation unless data

      data["unit_price_cents"] = price
      data["line_total_cents"] = line_total
      data["price_rule"] = price_rule
      summary["subtotal_cents"] = summary.fetch("items").sum { |entry| entry.fetch("line_total_cents") }
      summary["total_cents"] = summary["subtotal_cents"] + summary.fetch("fee_cents")
      FiscalAccountingReport.validate_commercial_summary!(summary:)
      FiscalAccountingReport.confirmation(summary:) if fiscal_confirmation_required?
    rescue FiscalAccountingReport::Invalid => error
      raise InvalidOperation, error.message
    end

    def fiscal_confirmation_required?
      Rails.configuration.x.fiscal_confirmation_enabled || @order.summary.key?("fiscal_confirmation")
    end

    def pending_request
      @order.order_cancellation_requests.lock.find_by(status: "pending")
    end

    def transition!(event)
      raise InvalidTransition unless @order.aasm.may_fire_event?(event)

      if event == :accept
        @order.send(:apply_workflow_transition!, event, fulfillment_at: Time.iso8601(@fulfillment_at), fulfillment: @fulfillment)
      else
        @order.send(:apply_workflow_transition!, event)
      end
    end

    def verify_fulfillment!
      expected = @order.group_delivery_version&.fulfillment || {
        "point" => @order.summary.fetch("point"), "slot_id" => @order.summary.fetch("slot_id"),
        "slot" => @order.summary.fetch("slot")
      }
      start_at = Time.iso8601(expected.fetch("slot").fetch("starts_at"))
      end_at = Time.iso8601(expected.fetch("slot").fetch("ends_at"))
      time = Time.iso8601(@fulfillment_at)
      raise ConsentRequired unless @fulfillment == expected && time >= start_at && time < end_at
      if @order.group_delivery_version && time != @order.group_delivery_version.final_fulfillment_at
        raise ConsentRequired
      end
    end

    def apply_stock!(target)
      items = @order.order_items.order(:product_id).to_a
      raise InconsistentReservation if items.empty? || items.any? { |item| item.stock_reservation_id.nil? }

      inventories = ProductInventory.where(product_id: items.map(&:product_id)).order(:product_id).lock.index_by(&:product_id)
      reservations = StockReservation.where(id: items.map(&:stock_reservation_id)).order(:id).lock.index_by(&:id)
      expected = @order.status == "submitted" ? "reserved" : "allocated"
      items.each do |item|
        reservation = reservations[item.stock_reservation_id]
        inventory = inventories[item.product_id]
        unless reservation && inventory && reservation.product_inventory_id == inventory.id &&
            reservation.product_id == item.product_id && reservation.actor_id == @order.user_id &&
            reservation.quantity == item.quantity && reservation.status == expected
          raise InconsistentReservation
        end
        reservation.product_inventory = inventory
        reservation.send(:apply_transition!, target, @actor)
      end
    end
end

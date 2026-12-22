require "digest"

class BillingB2cFollowupWorkflow
  class Invalid < StandardError; end
  class Conflict < Invalid; end

  def self.complete_handover?(event, items)
    expected = items.map { |item| { "order_item_id" => item.id, "quantity" => item.quantity.to_d.to_s("F") } }
      .sort_by { |item| item.fetch("order_item_id") }
    expected.any? && event.items == expected
  end

  def self.record_handover!(order:, event:, items:)
    BillingB2cFollowupGuard.verify!
    return unless complete_handover?(event, items)

    existing = BillingB2cFollowup.find_by(shop_id: order.shop_id, order_id: order.id)
    return existing if existing

    BillingB2cFollowup.create!(shop_id: order.shop_id, order_id: order.id, handover_event_id: event.id)
  end

  def self.evaluate!(actor:, order_id:, handover_event_id:, request_key:, pickup_invoice_requested:)
    BillingB2cFollowupGuard.verify!
    unless actor.is_a?(User) && BillingB2cHandover.valid_id?(actor.id) &&
        BillingB2cHandover.valid_id?(order_id) && BillingB2cHandover.valid_id?(handover_event_id) &&
        request_key.is_a?(String) && BillingB2cHandover::UUID.match?(request_key) &&
        [ true, false ].include?(pickup_invoice_requested)
      raise Invalid, "Invalid follow-up request"
    end
    raise Invalid, "Ambient transactions are not supported" if ActiveRecord::Base.connection.transaction_open?

    BillingB2cHandoverAccess.with_order!(actor_id: actor.id, order_id:) do |user, order, _items|
      BillingB2cFollowupGuard.verify!
      BillingB2cInvoiceWorkflow.send(:require_selected_owner!, user:, shop_id: order.shop_id)
      followup = BillingB2cFollowup.find_by!(shop_id: order.shop_id, order_id: order.id)
      digest = request_digest(order:, followup:, user:, handover_event_id:, pickup_invoice_requested:)
      existing = BillingB2cFollowupEvaluation.find_by(shop_id: order.shop_id, request_key:)
      if existing
        raise Conflict, "Follow-up key reused with different data" unless existing.request_digest == digest

        next existing
      end
      events = BillingB2cHandoverEvent.where(shop_id: order.shop_id, order_id: order.id)
      tip = events.order(id: :desc).first
      unless tip && tip.id == handover_event_id &&
          BillingB2cHandover.send(:chain_contains_event?, tip, followup.handover_event_id, events)
        raise Conflict, "Follow-up handover chain changed or is ambiguous"
      end
      result, blockers = assess!(user:, scoped_order: order, pickup_invoice_requested:)
      BillingB2cFollowupEvaluation.create!(
        shop_id: order.shop_id, order_id: order.id, followup_id: followup.id,
        handover_event_id: tip.id, actor_id: user.id, request_key:, request_digest: digest,
        result:, blocker_codes: blockers
      ).reload
    end
  end

  def self.validate_evaluation!(evaluation, user:, order:)
    followup = BillingB2cFollowup.find_by!(id: evaluation.followup_id, shop_id: order.shop_id, order_id: order.id)
    raise Invalid, "Invalid follow-up request key" unless BillingB2cHandover::UUID.match?(evaluation.request_key.to_s)

    requested = [ false, true ].find do |value|
      evaluation.request_digest == request_digest(order:, followup:, user:,
        handover_event_id: evaluation.handover_event_id, pickup_invoice_requested: value)
    end
    raise Invalid, "Invalid follow-up digest" if requested.nil?

    events = BillingB2cHandoverEvent.where(shop_id: order.shop_id, order_id: order.id)
    tip = events.order(id: :desc).first
    unless tip && tip.id == evaluation.handover_event_id &&
        BillingB2cHandover.send(:chain_contains_event?, tip, followup.handover_event_id, events)
      raise Conflict, "Follow-up handover chain changed or is ambiguous"
    end
    result, blockers = assess!(user:, scoped_order: order, pickup_invoice_requested: requested)
    unless evaluation.result == result && evaluation.blocker_codes == blockers
      raise Invalid, "Follow-up result does not match the locked facts"
    end
  end

  def self.request_digest(order:, followup:, user:, handover_event_id:, pickup_invoice_requested:)
    Digest::SHA256.hexdigest(
      [ 1, order.shop_id, order.id, followup.id, user.id, handover_event_id, pickup_invoice_requested ].to_json
    )
  end
  private_class_method :request_digest

  def self.assess!(user:, scoped_order:, pickup_invoice_requested:)
    BillingB2cInvoiceWorkflow.send(:require_test_access!)
    BillingB2cInvoiceWorkflow.send(:require_selected_owner!, user:, shop_id: scoped_order.shop_id)
    BillingB2cInvoiceWorkflow.send(:require_database_guards!)
    invoices = BillingDocument.where(shop_id: scoped_order.shop_id, b2c_order_id: scoped_order.id, kind: "invoice")
      .lock.limit(2).to_a
    raise Invalid, "Ambiguous invoice identity" if invoices.size > 1
    if invoices.one?
      BillingB2cInvoiceWorkflow.send(:verify_archived_document!, document: invoices.sole)
      return [ "eligible", [] ]
    end

    order, items, confirmation, context, fulfillment =
      BillingB2cInvoiceWorkflow.send(:locked_source!, scoped_order:)
    BillingB2cInvoiceWorkflow.send(:verify_no_pending_changes!, order:)
    BillingB2cInvoiceWorkflow.send(:active_handover!, order:, items:)
    if fulfillment.fetch("mode") == "pickup" && !pickup_invoice_requested &&
        context.fetch("invoice_request") == "not_requested"
      return [ "not_requested", [] ]
    end
    BillingB2cInvoiceWorkflow.send(:verify_pickup_declaration!, fulfillment:, context:, pickup_invoice_requested:)
    fiscal = BillingB2cFiscalCalculation.invoice!(order:)
    BillingB2cInvoiceWorkflow.send(:verify_fiscal_source!, fiscal:, order:, items:, confirmation:)
    total = fiscal.dig("totals", "total_cents")
    return [ "blocked", [ "fiscal" ] ] unless total.is_a?(Integer) && total.positive?
    begin
      BillingWorkflow.send(:issuer_for!, Shop.find(order.shop_id))
    rescue ActiveRecord::RecordNotFound
      return [ "blocked", [ "issuer" ] ]
    end
    [ "eligible", [] ]
  rescue BillingB2cInvoiceWorkflow::Invalid => error
    [ "blocked", blockers_for(error.code) ]
  rescue BillingB2cFiscalCalculation::Invalid
    [ "blocked", [ "fiscal" ] ]
  rescue BillingB2cInvoiceWorkflow::Unavailable, BillingB2cFiscalCalculation::Unavailable,
      BillingWorkflow::SchemaUnavailable, BillingDocumentFileArchive::InvalidFile,
      BillingDocumentFileArchive::IntegrityError, BillingDocumentFileArchive::MissingFile,
      OrderSubmission::InvalidConfirmation => error
    Rails.logger.warn("B2C follow-up assessment unavailable: #{error.class}")
    [ "blocked", [ "technical" ] ]
  end
  private_class_method :assess!

  def self.blockers_for(code)
    case code
    when :consumer_or_country_unconfirmed then %w[customer_kind sale_country]
    when :confirmation_mismatch, :invalid_checkout_confirmation then [ "confirmation" ]
    when :home_delivery_not_established, :fulfillment_context_conflict, :fulfillment_confirmation_mismatch
      [ "destination" ]
    when :handover_invalidated, :handover_missing_or_invalid, :handover_line_mismatch,
        :handover_chain_invalid, :handover_no_longer_active
      [ "handover" ]
    when :pending_order_change, :order_change_state_unavailable then [ "order_change" ]
    when :fiscal_source_mismatch, :fee_basis_mismatch then [ "fiscal" ]
    when :pickup_not_requested, :pickup_declaration_conflict, :unsupported_fulfillment then [ "unsupported" ]
    else [ "technical" ]
    end
  end
  private_class_method :blockers_for
end

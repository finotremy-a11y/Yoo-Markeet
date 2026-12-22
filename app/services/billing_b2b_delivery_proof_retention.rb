class BillingB2bDeliveryProofRetention
  Result = Data.define(:proof_id, :order_id, :status, :order_retention_until, :invoice_retention_until)
  class Unavailable < StandardError; end

  TERMINAL_ACTIONS = %w[deliver accept_cancellation refuse].freeze
  TERMINAL_STATUSES = %w[delivered cancelled refused].freeze
  EVENT_ACTIONS = %w[view verify contest].freeze

  # Review results are advisory and never authorize deletion.
  def self.reassess!(actor:, at: Time.current)
    BillingB2bSyntheticIssuance.verify_access!
    BillingB2bDeliveryProofAccess.verify!
    raise Unavailable, "A top-level transaction is required" if ApplicationRecord.connection.transaction_open?
    raise ArgumentError unless at.is_a?(Time)

    shop_id = ActsAsTenant.current_tenant&.id
    raise Pundit::NotAuthorizedError unless shop_id

    RetentionHold.authorize!(actor)
    results = []
    BillingB2bDeliveryProof.where(shop_id:).find_each do |candidate|
      result = ApplicationRecord.transaction(requires_new: true) do
        RetentionHold.authorize!(actor, lock: true)
        shop = Shop.lock.find(shop_id)
        order = Order.lock.find_by!(id: candidate.order_id, shop_id:)
        note = DeliveryNote.lock.find_by!(id: candidate.delivery_note_id, shop_id:, order_id: order.id)
        proof = BillingB2bDeliveryProof.lock.find_by!(id: candidate.id, shop_id:, order_id: order.id,
          delivery_note_id: note.id)
        decision = decision_for_note_locked!(shop:, order:, note:, at:)
        raise Unavailable, "Proof disappeared during review" unless decision

        Result.new(proof_id: proof.id, order_id: order.id, status: decision.status,
          order_retention_until: decision.order_retention_until, invoice_retention_until: decision.invoice_retention_until)
      end
      results << result
    end
    results
  end

  def self.decision_for_note_locked!(shop:, order:, note:, at:)
    BillingB2bSyntheticIssuance.verify_access!
    BillingB2bDeliveryProofAccess.verify!
    raise Unavailable unless shop.id == order.shop_id && note.shop_id == shop.id && note.order_id == order.id

    ActsAsTenant.with_tenant(shop) do
      proof = BillingB2bDeliveryProof.lock.find_by(shop_id: shop.id, order_id: order.id, delivery_note_id: note.id)
      next nil unless proof

      held = RetentionHold.active.exists?(record_type: "Order", record_id: order.id)
      contested = contested_for_note_locked?(shop:, order:, note:)
      events = terminal_events_for_locked(order)
      invoice_state, invoice_until = invoice_for_locked(order:, note:, at:)
      BillingB2bDeliveryProofRetentionDecision.call(
        order_status: order.status, terminal_events: events, note_event_id: note.order_event_id,
        anonymized_at: order.anonymized_at&.to_time, invoice_state:, invoice_until:, held:, contested:,
        at: at.to_time, today: at.in_time_zone("Paris").to_date
      )
    end
  end

  def self.contested_for_note_locked?(shop:, order:, note:)
    BillingB2bSyntheticIssuance.verify_access!
    BillingB2bDeliveryProofAccess.verify!
    raise Unavailable unless shop.id == order.shop_id && note.shop_id == shop.id && note.order_id == order.id

    ActsAsTenant.with_tenant(shop) do
      proof = BillingB2bDeliveryProof.find_by(shop_id: shop.id, order_id: order.id, delivery_note_id: note.id)
      next false unless proof

      events = BillingB2bDeliveryProofEvent.where(shop_id: shop.id, order_id: order.id,
        delivery_note_id: note.id, proof_id: proof.id)
      raise Unavailable, "Unknown proof history" if events.where.not(action: EVENT_ACTIONS).exists?

      events.where(action: "contest").exists?
    end
  end

  def self.terminal_events_for_locked(order)
    rows = OrderEvent.where(shop_id: order.shop_id, order_id: order.id)
      .where("action IN (?) OR (to_status IN (?) AND from_status IS DISTINCT FROM to_status)",
        TERMINAL_ACTIONS, TERMINAL_STATUSES)
      .order(:id).lock.pluck(:id, :action, :from_status, :to_status, :created_at)
    rows.map do |id, action, from, to, occurred_at|
      { id:, action:, from_status: from, to_status: to, occurred_at: occurred_at&.to_time }
    end
  end
  private_class_method :terminal_events_for_locked

  def self.invoice_for_locked(order:, note:, at:)
    links = BillingDocumentDelivery.where(shop_id: order.shop_id, delivery_note_id: note.id).order(:id).lock.to_a
    marker = BillingB2bSyntheticIssuance.lock.find_by(shop_id: order.shop_id, delivery_note_id: note.id)
    link_ids = links.map(&:billing_document_id)
    if BillingB2bSyntheticRetention.unlinked_invoice?(shop_id: order.shop_id, note_id: note.id, linked_ids: link_ids)
      return [ :unknown, nil ]
    end
    state = BillingB2bDeliveryProofRetentionDecision.invoice_state(
      link_document_ids: link_ids, marker_present: marker.present?,
      marker_document_id: marker&.billing_document_id
    )
    return [ state, nil ] unless state == :issued
    return [ :unknown, nil ] unless marker.marked_at && marker.marked_at <= at
    if order.anonymized_at?
      return [ :unknown, nil ] unless marker.source_detached_at? &&
        marker.source_detached_at >= marker.marked_at && marker.source_detached_at <= order.anonymized_at &&
        note.professional_customer_id.nil? && !note.anonymized_at?
    elsif marker.source_detached_at? || note.professional_customer_id.nil? || note.anonymized_at?
      return [ :unknown, nil ]
    end

    decision = BillingB2bSyntheticRetention.invoice_decision_for_locked!(order:, note:, marker:, at:)
    return [ :unknown, nil ] unless decision.minimum_retention_until.instance_of?(Date)

    [ :issued, decision.minimum_retention_until ]
  rescue ActiveRecord::RecordNotFound, BillingB2bSyntheticIssuance::Invalid
    [ :unknown, nil ]
  end
  private_class_method :invoice_for_locked
end

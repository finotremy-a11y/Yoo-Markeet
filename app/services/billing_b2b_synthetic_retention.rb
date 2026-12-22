class BillingB2bSyntheticRetention
  def self.detach_source!(order:, note:, at:)
    BillingB2bSyntheticIssuance.verify_access!
    note = DeliveryNote.lock.find_by!(id: note.id, shop_id: order.shop_id, order_id: order.id)
    marker = BillingB2bSyntheticIssuance.lock.find_by(shop_id: order.shop_id, delivery_note_id: note.id)
    link_ids = BillingDocumentDelivery.where(shop_id: order.shop_id, delivery_note_id: note.id).pluck(:billing_document_id)
    if unlinked_invoice?(shop_id: order.shop_id, note_id: note.id, linked_ids: link_ids)
      raise BillingB2bSyntheticIssuance::Invalid, "Invoice source has no matching delivery link"
    end
    unless marker
      if link_ids.any?
        raise BillingB2bSyntheticIssuance::Invalid, "Invoice linkage has no verified synthetic issuance"
      end
      return nil
    end

    decision = decision_for_locked!(order:, note:, marker:, at:)
    raise BillingB2bSyntheticIssuance::Invalid if note.anonymized_at? || order.anonymized_at? || at < marker.marked_at
    if marker.source_detached_at?
      raise BillingB2bSyntheticIssuance::Invalid if note.professional_customer_id.present?
    else
      raise BillingB2bSyntheticIssuance::Invalid if note.professional_customer_id.nil?
    end

    DeliveryNote.where(id: note.id, shop_id: order.shop_id).update_all(professional_customer_id: nil)
    marker.update!(source_detached_at: at) unless marker.source_detached_at?
    decision
  end

  def self.detached_note_ids(shop_id:)
    BillingB2bSyntheticIssuance.verify_access!
    detached_notes = DeliveryNote.where(shop_id:, professional_customer_id: nil, anonymized_at: nil).select(:id)
    BillingB2bSyntheticIssuance.where(shop_id:, delivery_note_id: detached_notes)
      .where.not(source_detached_at: nil).select(:delivery_note_id)
  end

  def self.unlinked_invoice?(shop_id:, note_id:, linked_ids:)
    draft_ids = InvoiceDraftDelivery.where(shop_id:, delivery_note_id: note_id).select(:invoice_draft_id)
    BillingDocument.where(shop_id:, kind: "invoice", invoice_draft_id: draft_ids).where.not(id: linked_ids).exists?
  end

  # Review results are advisory; neither notes nor files are purged here.
  def self.reassess!(at: Time.current)
    BillingB2bSyntheticIssuance.verify_access!
    counts = Hash.new(0)
    proof_table_exists = BillingB2bDeliveryProof.table_exists?
    ActsAsTenant.without_tenant do
      BillingB2bSyntheticIssuance.where.not(source_detached_at: nil).find_each do |candidate|
        BillingB2bSyntheticIssuance.transaction(requires_new: true) do
          shop = Shop.lock.find(candidate.shop_id)
          note = DeliveryNote.find_by!(id: candidate.delivery_note_id, shop_id: candidate.shop_id)
          order = Order.lock.find_by!(id: note.order_id, shop_id: candidate.shop_id)
          next unless order.anonymized_at?

          note.lock!
          marker = BillingB2bSyntheticIssuance.lock.find_by!(id: candidate.id, shop_id: candidate.shop_id,
            delivery_note_id: note.id)
          raise BillingB2bSyntheticIssuance::Invalid unless marker.source_detached_at? &&
            note.professional_customer_id.nil? && !note.anonymized_at?

          if RetentionHold.active.exists?(record_type: "Order", record_id: order.id)
            counts[:held] += 1
            next
          end
          if proof_table_exists
            unless BillingB2bDeliveryProofWorkflow.enabled?
              counts[:unknown] += 1
              next
            end
            proof_decision = BillingB2bDeliveryProofRetention.decision_for_note_locked!(shop:, order:, note:, at:)
            if proof_decision
              status = proof_decision.status == :review_required ? :review_due : proof_decision.status
              counts[status] += 1
              next
            end
          end

          result = decision_for_locked!(order:, note:, marker:, at:)
          counts[result.status] += 1
        end
      end
    end
    counts
  end

  def self.invoice_decision_for_locked!(order:, note:, marker:, at:)
    BillingB2bSyntheticIssuance.verify_access!
    decision_for_locked!(order:, note:, marker:, at:)
  end

  def self.decision_for_locked!(order:, note:, marker:, at:)
    document = BillingDocument.lock.find_by!(id: marker.billing_document_id, shop_id: order.shop_id, kind: "invoice")
    link = BillingDocumentDelivery.lock.find_by(
      shop_id: order.shop_id, billing_document_id: document.id, delivery_note_id: note.id
    )
    raise BillingB2bSyntheticIssuance::Invalid unless link && marker.marked_at?

    held = RetentionHold.active.exists?(record_type: "Order", record_id: order.id)
    documents = [ document ] + BillingDocument.where(shop_id: order.shop_id, original_invoice_id: document.id, kind: "credit")
      .order(:id).lock.to_a
    closures = documents.map { |piece| confirmed_closure_for(piece) }
    BillingB2bSyntheticRetentionDecision.call(held:, confirmed_closures: closures, today: at.in_time_zone("Paris").to_date)
  end
  private_class_method :decision_for_locked!

  def self.confirmed_closure_for(document)
    return unless document.issued_on.instance_of?(Date)

    periods = BillingAccountingPeriod.where(shop_id: document.shop_id, billing_issuer_id: document.billing_issuer_id)
      .where("starts_on <= ?", document.issued_on).order(:id).lock.to_a
    status = BillingAccountingPeriodStatus.for_periods(issued_on: document.issued_on, periods:)
    return unless status.status == :known

    period = periods.find { |item| item.closed_on && item.closed_on >= document.issued_on }
    return unless period&.confirmed_at && period.confirmed_by_id && period.evidence_reference.present? &&
      period.change_reason.present?

    period.closed_on
  end
  private_class_method :confirmed_closure_for
end

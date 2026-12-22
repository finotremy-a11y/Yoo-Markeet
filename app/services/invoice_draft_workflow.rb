class InvoiceDraftWorkflow
  class InvalidSelection < StandardError; end
  class InvalidSource < InvalidSelection
    attr_reader :reason

    def initialize(reason)
      @reason = reason
      super(reason.to_s)
    end
  end
  class AlreadyIncluded < StandardError; end
  class InvalidTransition < StandardError; end

  def self.prepare!(actor:, customer_id:, month:, note_ids:, key:, all_available: false, expected_note_ids: nil)
    validate_key!(key)
    unless month.is_a?(String) && month.match?(/\A[1-9]\d{3}-(?:0[1-9]|1[0-2])\z/) && note_ids.is_a?(Array) &&
        (all_available == true || (all_available == false && note_ids.present?)) &&
        note_ids.all? { |id| id.is_a?(Integer) && id.positive? } && note_ids.uniq.size == note_ids.size &&
        (!all_available || note_ids.empty?) &&
        (expected_note_ids.nil? || (all_available && expected_note_ids.is_a?(Array) &&
          expected_note_ids.all? { |id| id.is_a?(Integer) && id.positive? } &&
          expected_note_ids.uniq.size == expected_note_ids.size))
      raise InvalidSelection
    end
    begin
      date = Date.strptime("#{month}-01", "%Y-%m-%d")
    rescue Date::Error
      raise InvalidSelection
    end
    with_seller(actor) do |user, shop|
      customer = ProfessionalCustomer.find_by(id: customer_id)
      raise InvalidSelection unless customer
      InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: customer.id, user_id: user.id)

      existing = InvoiceDraft.find_by(preparation_key: key)
      if existing
        unless existing.professional_customer_id == customer.id && existing.month == date &&
            existing.selection_mode == (all_available ? "month" : "selected") &&
            (all_available || existing.invoice_draft_deliveries.order(:delivery_note_id).pluck(:delivery_note_id) == note_ids.sort)
          raise InvalidSelection
        end
        existing_ids = existing.delivery_notes.order(:id).lock.pluck(:id)
        raise InvalidSelection if expected_note_ids && existing_ids.sort != expected_note_ids.sort
        scope = InvoiceDraftReadableNotes.restrict(DeliveryNotePolicy::Scope.new(user, DeliveryNote).resolve, user: user)
        allowed_ids = scope.where(id: existing_ids).pluck(:id)
        raise InvalidSelection unless existing_ids.sort == allowed_ids.sort
        if test_delivery_proofs?
          raise InvalidSelection if existing_ids.empty?

          notes = existing.delivery_notes.order(:id).preload(order: :order_items).lock.to_a
          start_at, end_at = InvoiceDraft.month_bounds(date)
          select_verified_deliveries!(notes, all_available: false, start_at:, end_at:)
        end
        next existing
      end
      available = sources_for_month(
        DeliveryNote.where(professional_customer_id: customer.id, anonymized_at: nil), date:
      )
      available = BilledDeliveryNotes.exclude(available, shop_id: shop.id)
      if all_available
        available = available.where.not(id: InvoiceDraftDelivery.where(released_at: nil).select(:delivery_note_id))
      else
        available = available.where(id: note_ids)
      end
      notes = available.order(:id).preload(order: :order_items).lock.to_a
      raise InvalidSelection if notes.empty? || (!all_available && notes.size != note_ids.size)
      note_ids = notes.map(&:id)
      scope = InvoiceDraftReadableNotes.restrict(DeliveryNotePolicy::Scope.new(user, DeliveryNote).resolve, user: user)
      allowed_ids = scope.where(id: note_ids).pluck(:id)
      raise InvalidSelection unless note_ids.sort == allowed_ids.sort
      raise AlreadyIncluded if InvoiceDraftDelivery.where(delivery_note_id: note_ids, released_at: nil).exists?

      notes = select_sources!(notes, customer_id: customer.id, all_available:)
      if test_delivery_proofs?
        start_at, end_at = InvoiceDraft.month_bounds(date)
        notes = select_verified_deliveries!(notes, all_available:, start_at:, end_at:)
      end
      raise InvalidSelection if expected_note_ids && notes.map(&:id).sort != expected_note_ids.sort

      draft = InvoiceDraft.create!(shop: shop, professional_customer: customer, month: date, preparation_key: key,
        selection_mode: all_available ? "month" : "selected")
      notes.each { |note| draft.invoice_draft_deliveries.create!(shop: shop, delivery_note: note) }
      draft.invoice_draft_events.create!(shop: shop, actor: user, action: "prepare")
      draft
    end
  end

  def self.generate!(actor:, draft_id:, key:)
    validate_key!(key)
    with_seller(actor) do |user, shop|
      draft = InvoiceDraft.lock.find(draft_id)
      existing = draft.invoice_draft_versions.find_by(generation_key: key)
      next existing if existing
      raise InvalidTransition if draft.abandoned?

      notes = draft.delivery_notes.order(:id).preload(order: :order_items).lock.to_a
      raise InvalidSelection if notes.empty?
      check_sources!(notes, customer_id: draft.professional_customer_id)
      if test_delivery_proofs?
        start_at, end_at = InvoiceDraft.month_bounds(draft.month)
        proofs = verified_delivery_batch!(notes)
        notes.each { |note| verified_delivery!(note, start_at:, end_at:, proofs:) }
      end
      deliveries = notes.map do |note|
        delivered_at = if proofs
          proof = proofs.fetch(note.id)
          proof.actual_at.to_time.getlocal(proof.actual_offset_seconds)
        else
          note.delivered_at
        end
        { "note_id" => note.id, "delivered_at" => delivered_at.iso8601(6), "content" => note.snapshot.deep_dup }
      end

      draft.send(:apply_document_transition!, :generate)
      version = draft.invoice_draft_versions.create!(
        shop: shop, number: draft.version_count, generation_key: key,
        snapshot: {
          "month" => draft.month.iso8601, "deliveries" => deliveries,
          "subtotal_cents" => deliveries.sum { |data| data.fetch("content").fetch("subtotal_cents") },
          "fee_cents" => deliveries.sum { |data| data.fetch("content").fetch("fee_cents") },
          "total_cents" => deliveries.sum { |data| data.fetch("content").fetch("total_cents") }
        }
      )
      DraftDocumentPdf.invoice(version, deliveries: deliveries, masked: false)
      draft.invoice_draft_events.create!(shop: shop, actor: user, action: "generate", invoice_draft_version: version)
      version
    end
  end

  def self.sources_for_month(scope, date:)
    start_at, end_at = InvoiceDraft.month_bounds(date)
    if test_delivery_proofs?
      scope.where(id: BillingB2bDeliveryProofWorkflow.note_ids_in_period(start_at:, end_at:))
    else
      scope.where(delivered_at: start_at...end_at)
    end
  end

  def self.test_delivery_proofs?
    Rails.env.test? && ENV["BILLING_B2B_DELIVERY_PROOF_TEST"] == "1"
  end
  private_class_method :test_delivery_proofs?

  def self.select_verified_deliveries!(notes, all_available:, start_at:, end_at:)
    proofs = verified_delivery_batch!(notes, skip_ineligible: all_available)
    if all_available
      notes = notes.select do |note|
        verified_delivery!(note, start_at:, end_at:, proofs:)
        true
      rescue InvalidSource
        false
      end
      raise InvalidSource.new(:no_eligible_notes) if notes.empty?
    else
      notes.each { |note| verified_delivery!(note, start_at:, end_at:, proofs:) }
    end
    notes
  end
  private_class_method :select_verified_deliveries!

  def self.verified_delivery_batch!(notes, skip_ineligible: false)
    BillingB2bDeliveryProofWorkflow.eligible_batch!(notes:, skip_ineligible:)
  rescue BillingB2bDeliveryProofWorkflow::Ineligible => error
    raise InvalidSource.new(:delivery_proof_unverified), cause: error
  end
  private_class_method :verified_delivery_batch!

  def self.verified_delivery!(note, start_at:, end_at:, proofs: nil)
    proof = proofs ? proofs[note.id] : BillingB2bDeliveryProofWorkflow.eligible!(note:)
    unless proof && proof.actual_at.respond_to?(:to_time) && proof.actual_offset_seconds.is_a?(Integer) &&
        proof.actual_offset_seconds.between?(-86_399, 86_399)
      raise InvalidSource.new(:delivery_proof_unverified)
    end
    unless proof.actual_at.to_time >= start_at && proof.actual_at.to_time < end_at
      raise InvalidSource.new(:delivery_proof_wrong_month)
    end
    proof
  rescue BillingB2bDeliveryProofWorkflow::Ineligible => error
    raise InvalidSource.new(:delivery_proof_unverified), cause: error
  end
  private_class_method :verified_delivery!

  def self.select_sources!(notes, customer_id:, all_available:)
    if all_available
      notes = notes.reject { |note| InvoiceDraftSourceCheck.note_reasons(note).any? }
      raise InvalidSource.new(:no_eligible_notes) if notes.empty?
    end
    check_sources!(notes, customer_id:)
    notes
  end
  private_class_method :select_sources!

  def self.check_sources!(notes, customer_id:)
    notes.each do |note|
      raise InvalidSource.new(:customer_mismatch) unless note.professional_customer_id == customer_id

      reason = InvoiceDraftSourceCheck.note_reasons(note).first
      raise InvalidSource.new(reason) if reason
    end
    raise InvalidSource.new(:mixed_price_bases) unless
      InvoiceDraftSourceCheck.compatible_price_bases?(notes.map(&:snapshot))
  end
  private_class_method :check_sources!

  def self.abandon!(actor:, draft_id:)
    with_seller(actor) do |user, shop|
      draft = InvoiceDraft.lock.find(draft_id)
      next draft if draft.abandoned?

      draft.send(:apply_document_transition!, :abandon)
      draft.invoice_draft_deliveries.where(released_at: nil).update_all(released_at: draft.abandoned_at)
      draft.invoice_draft_events.create!(shop: shop, actor: user, action: "abandon")
      draft
    end
  end

  def self.validate_key!(key)
    raise InvalidSelection unless key.is_a?(String) && key.present? && key.length <= 128
  end
  private_class_method :validate_key!

  def self.with_seller(actor)
    InvoiceDraft.transaction(requires_new: true) do
      raise Pundit::NotAuthorizedError unless actor&.id && ActsAsTenant.current_tenant && Current.session&.user_id == actor.id

      user = User.lock("FOR NO KEY UPDATE").find(actor.id)
      session = Session.lock.find_by(id: Current.session.id, user_id: user.id)
      raise Pundit::NotAuthorizedError unless user.active? && session&.resume!

      shop = Shop.lock.find(ActsAsTenant.current_tenant.id)
      access = ShopAccess.resolve(user:)
      allowed = (shop.user_id == user.id && user.seller?) ||
        (access&.staff? && access.shop.id == shop.id && access.allows?("invoice_drafts"))
      raise Pundit::NotAuthorizedError unless allowed && shop.closed_at.nil?

      Current.set(shop_access: access) { yield user, shop }
    end
  end
  private_class_method :with_seller
end

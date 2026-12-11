class InvoiceDraftWorkflow
  class InvalidSelection < StandardError; end
  class AlreadyIncluded < StandardError; end
  class InvalidTransition < StandardError; end

  def self.prepare!(actor:, customer_id:, month:, note_ids:, key:, all_available: false)
    validate_key!(key)
    unless month.is_a?(String) && month.match?(/\A[1-9]\d{3}-(?:0[1-9]|1[0-2])\z/) && note_ids.is_a?(Array) &&
        (all_available == true || (all_available == false && note_ids.present?)) &&
        note_ids.all? { |id| id.is_a?(Integer) && id.positive? } && note_ids.uniq.size == note_ids.size &&
        (!all_available || note_ids.empty?)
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
        if all_available
          existing_ids = existing.delivery_notes.order(:id).lock.pluck(:id)
          scope = InvoiceDraftReadableNotes.restrict(DeliveryNotePolicy::Scope.new(user, DeliveryNote).resolve, user: user)
          allowed_ids = scope.where(id: existing_ids).pluck(:id)
          raise InvalidSelection unless existing_ids.sort == allowed_ids.sort
        end
        next existing
      end
      start_at, end_at = InvoiceDraft.month_bounds(date)
      available = DeliveryNote.where(professional_customer_id: customer.id, anonymized_at: nil, delivered_at: start_at...end_at)
      if all_available
        available = available.where.not(id: InvoiceDraftDelivery.where(released_at: nil).select(:delivery_note_id))
      else
        available = available.where(id: note_ids)
      end
      notes = available.order(:id).lock.to_a
      raise InvalidSelection if notes.empty? || (!all_available && notes.size != note_ids.size)
      note_ids = notes.map(&:id)
      scope = InvoiceDraftReadableNotes.restrict(DeliveryNotePolicy::Scope.new(user, DeliveryNote).resolve, user: user)
      allowed_ids = scope.where(id: note_ids).pluck(:id)
      raise InvalidSelection unless note_ids.sort == allowed_ids.sort
      raise AlreadyIncluded if InvoiceDraftDelivery.where(delivery_note_id: note_ids, released_at: nil).exists?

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

      deliveries = draft.delivery_notes.order(:id).lock.map do |note|
        { "note_id" => note.id, "delivered_at" => note.delivered_at.iso8601(6), "content" => note.snapshot.deep_dup }
      end
      raise InvalidSelection if deliveries.empty?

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

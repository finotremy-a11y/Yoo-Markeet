class BillingInvoicePreview
  Sources = Data.define(:version_id, :deliveries, :issuer_identity, :customer_name, :billing_addresses)
  Result = Data.define(:sources, :payment)

  def self.sources!(actor:, draft_id:)
    with_sources!(actor:, draft_id:) do |version, deliveries, customer, shop|
      source_summary(version:, deliveries:, customer:, shop:)
    end
  end

  def self.calculate!(actor:, draft_id:, version_id:, fresh_produce:)
    with_sources!(actor:, draft_id:) do |version, deliveries, customer, shop|
      raise BillingWorkflow::Invalid.new(:stale_version) unless version.id == version_id

      payment = BillingWorkflow.send(:preview_fresh_produce_payment!, details: { fresh_produce: }, deliveries:,
        issued_at: Time.current.to_time)
      Result.new(sources: source_summary(version:, deliveries:, customer:, shop:), payment:)
    end
  end

  def self.with_sources!(actor:, draft_id:)
    BillingOriginalIssuanceWorkflow.require_enabled!
    InvoiceDraftWorkflow.send(:with_seller, actor) do |user, shop|
      BillingOriginalIssuanceWorkflow.require_enabled!
      BillingWorkflow.send(:require_locked_session!)
      BillingWorkflow.send(:require_database_guards!)
      BillingB2bSyntheticIssuance.verify_access!
      draft = InvoiceDraft.lock.find(draft_id)
      raise Pundit::NotAuthorizedError unless BillingDocumentPolicy.new(user, draft).issue?
      raise BillingWorkflow::Invalid.new(:draft_unavailable) unless draft.generated? && draft.professional_customer_id

      customer = InvoiceDraftAccessLock.lock_customer!(shop_id: shop.id, customer_id: draft.professional_customer_id, user_id: user.id)
      version = draft.invoice_draft_versions.order(number: :desc).lock.first
      raise BillingWorkflow::Invalid.new(:stale_version) unless version && version.redacted_at.nil?

      ids = draft.invoice_draft_deliveries.where(released_at: nil).order(:delivery_note_id).pluck(:delivery_note_id)
      notes = BillingWorkflow.send(:authorized_notes!, user:, ids:, customer_id: draft.professional_customer_id)
      deliveries = version.snapshot.fetch("deliveries")
      unless deliveries.is_a?(Array) && deliveries.all? { |delivery| delivery.is_a?(Hash) } &&
          deliveries.map { |delivery| delivery.fetch("note_id") }.sort == ids
        raise BillingWorkflow::Invalid.new(:source_mismatch)
      end
      by_id = notes.index_by(&:id)
      unless deliveries.all? { |delivery| delivery.fetch("content") == by_id.fetch(delivery.fetch("note_id")).snapshot }
        raise BillingWorkflow::Invalid.new(:source_mismatch)
      end
      BillingWorkflow.send(:verify_delivery_proofs!, notes:, deliveries:)
      raise BillingWorkflow::Invalid.new(:invoice_exists) if BillingDocument.where(kind: "invoice", invoice_draft_id: draft.id).exists?
      raise BillingWorkflow::Invalid.new(:delivery_already_billed) if BillingDocumentDelivery.where(delivery_note_id: ids).exists?

      yield version, deliveries, customer, shop
    end
  rescue KeyError, TypeError => error
    raise BillingWorkflow::Invalid.new(:source_mismatch), cause: error
  end
  private_class_method :with_sources!

  def self.source_summary(version:, deliveries:, customer:, shop:)
    values = deliveries.map do |delivery|
      terms = delivery.dig("content", "professional", "payment_terms")
      unless terms.nil? || terms.is_a?(String) && terms.valid_encoding?
        raise BillingWorkflow::Invalid.new(:source_mismatch)
      end
      { note_id: delivery.fetch("note_id"), delivered_at: delivery.fetch("delivered_at"), payment_terms: terms }.freeze
    end.freeze
    assignment = BillingIssuerShop.lock.find_by(shop_id: shop.id)
    issuer = BillingIssuer.lock.find_by(id: assignment.billing_issuer_id, shop_id: shop.id) if assignment
    identity = issuer&.legal_identity
    unless identity.nil? || identity.is_a?(Hash) && BillingLegalSnapshot::ISSUER_FIELDS.all? do |field|
        value = identity[field.to_s]
        value.nil? || value.is_a?(String) && value.valid_encoding?
      end
      raise BillingWorkflow::Invalid.new(:legal_data_incomplete)
    end

    addresses = ProfessionalAddress.where(shop_id: shop.id, professional_customer_id: customer.id,
      purpose: "billing", archived_at: nil).order(:id).lock("FOR SHARE").pluck(:id, :address)
    Sources.new(version_id: version.id, deliveries: values, issuer_identity: identity,
      customer_name: customer.name, billing_addresses: addresses)
  end
  private_class_method :source_summary
end

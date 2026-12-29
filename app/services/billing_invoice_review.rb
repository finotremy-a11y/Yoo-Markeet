require "digest"

class BillingInvoiceReview
  PURPOSE = "billing-invoice-review-test"
  CONTINUATION_PURPOSE = "billing-invoice-review-preparation-test"
  Result = Data.define(:token, :legal, :fiscal, :snapshot)
  Preparation = Data.define(:token, :context, :fresh_produce, :version_id)

  def self.continuation!(actor:, draft_id:, version_id:, fresh_produce:, preview:)
    preparation!(actor:, draft_id:, version_id:, fresh_produce:, preview:)
  end

  def self.resume!(actor:, draft_id:, token:)
    raise BillingWorkflow::Invalid.new(:stale_review) unless token.is_a?(String) && token.bytesize <= 200_000

    payload = verifier.verified(token, purpose: CONTINUATION_PURPOSE)
    unless payload.is_a?(Hash) && payload["actor_id"] == actor&.id && payload["session_id"] == Current.session&.id &&
        payload["shop_id"] == ActsAsTenant.current_tenant&.id && payload["draft_id"] == draft_id &&
        payload["version_id"].is_a?(Integer) && payload["fresh_produce"].is_a?(Hash) && payload["fingerprint"].is_a?(String)
      raise BillingWorkflow::Invalid.new(:stale_review)
    end
    preparation!(actor:, draft_id:, version_id: payload.fetch("version_id"),
      fresh_produce: payload.fetch("fresh_produce").deep_symbolize_keys, expected: payload.fetch("fingerprint"), token:)
  end

  def self.preparation!(actor:, draft_id:, version_id:, fresh_produce:, preview: nil, expected: nil, token: nil)
    BillingInvoicePreview.send(:with_sources!, actor:, draft_id:) do |version, deliveries, customer, shop|
      raise BillingWorkflow::Invalid.new(:stale_version) unless version.id == version_id

      sources = BillingInvoicePreview.send(:source_summary, version:, deliveries:, customer:, shop:)
      payment = BillingWorkflow.send(:preview_fresh_produce_payment!, details: { fresh_produce: }, deliveries:,
        issued_at: Time.current.to_time)
      if preview && (preview.sources != sources || stable_payment(preview.payment) != stable_payment(payment))
        raise BillingWorkflow::Invalid.new(:stale_review)
      end
      notes = BillingWorkflow.send(:authorized_notes!, user: actor,
        ids: deliveries.map { |delivery| delivery.fetch("note_id") }.sort, customer_id: customer.id)
      requirements = BillingFiscalCalculation.invoice_fee_requirements!(version.snapshot)
      exemptions = deliveries.flat_map do |delivery|
        items = delivery.fetch("content").fetch("items")
        raise BillingWorkflow::Invalid.new(:source_mismatch) unless items.is_a?(Array)

        items.filter_map do |item|
          next unless item.fetch("tax_treatment") == "exempt"

          item.fetch("tax_legal_reference")
        end
      end.uniq
      context = {
        issuer_identity: sources.issuer_identity, customer_name: sources.customer_name,
        billing_addresses: sources.billing_addresses, payment:, exemptions:, fee_requirements: requirements,
        deliveries: deliveries.map do |delivery|
          content = delivery.fetch("content")
          { note_id: delivery.fetch("note_id"), payment_terms: content.dig("professional", "payment_terms"),
            fee_cents: content.fetch("fee_cents") }
        end
      }
      fingerprint = Digest::SHA256.hexdigest(ActiveSupport::JSON.encode(
        version: version.snapshot, customer: customer.attributes, sources: sources.to_h,
        payment: stable_payment(payment), proof_state: proof_state(notes)
      ))
      if expected && !ActiveSupport::SecurityUtils.secure_compare(fingerprint, expected)
        raise BillingWorkflow::Invalid.new(:stale_review)
      end
      token ||= verifier.generate({
        "actor_id" => actor.id, "session_id" => Current.session.id, "shop_id" => shop.id,
        "draft_id" => draft_id, "version_id" => version_id, "fresh_produce" => fresh_produce.deep_stringify_keys,
        "fingerprint" => fingerprint
      }, purpose: CONTINUATION_PURPOSE, expires_in: 15.minutes)
      Preparation.new(token:, context:, fresh_produce:, version_id:)
    end
  rescue BillingFiscalCalculation::Invalid => error
    raise BillingWorkflow::Invalid.new(error.code), cause: error
  rescue FiscalTtcConversion::Unreconstructible => error
    raise BillingWorkflow::Invalid.new(:unreconstructible_ttc), cause: error
  end
  private_class_method :preparation!

  def self.review!(actor:, draft_id:, version_id:, legal_details:, fee_qualifications: [])
    BillingInvoicePreview.send(:with_sources!, actor:, draft_id:) do |version, deliveries, customer, shop|
      raise BillingWorkflow::Invalid.new(:stale_version) unless version.id == version_id

      notes = BillingWorkflow.send(:authorized_notes!, user: actor,
        ids: deliveries.map { |delivery| delivery.fetch("note_id") }.sort, customer_id: customer.id)
      fiscal = BillingFiscalCalculation.invoice!(version.snapshot, fee_qualifications:)
      BillingWorkflow.send(:verify_accepted_confirmations!, notes:, fiscal:)
      issuer = BillingWorkflow.send(:issuer_for!, shop)
      payment = BillingWorkflow.send(:fresh_produce_payment!, details: legal_details,
        deliveries:, issued_at: Time.current.to_time, actor_id: actor.id)
      details = legal_details.except(:fresh_produce)
      legal = BillingLegalSnapshot.invoice!(details:, issuer: issuer.fetch(:snapshot), customer:,
        deliveries:, actor:, fiscal:, snapshot_version: 5, fresh_payment: payment)
      fingerprint = fingerprint(version:, customer:, issuer:, fiscal:, legal:, notes:)
      payload = {
        "actor_id" => actor.id, "session_id" => Current.session.id, "shop_id" => shop.id,
        "draft_id" => draft_id, "version_id" => version_id, "request_key" => SecureRandom.uuid,
        "legal_details" => legal_details.deep_stringify_keys,
        "fee_qualifications" => fee_qualifications.map(&:deep_stringify_keys), "fingerprint" => fingerprint
      }
      token = verifier.generate(payload, purpose: PURPOSE, expires_in: 15.minutes)
      Result.new(token:, legal:, fiscal:, snapshot: version.snapshot)
    end
  rescue BillingFiscalCalculation::Invalid => error
    raise BillingWorkflow::Invalid.new(error.code), cause: error
  rescue FiscalTtcConversion::Unreconstructible => error
    raise BillingWorkflow::Invalid.new(:unreconstructible_ttc), cause: error
  rescue FiscalPreparationReconciliation::Mismatch => error
    raise BillingWorkflow::Invalid.new(:fiscal_reconciliation_mismatch), cause: error
  end

  def self.confirm!(actor:, draft_id:, token:, confirmed:)
    raise BillingWorkflow::Invalid.new(:review_confirmation_required) unless confirmed == true
    raise BillingWorkflow::Invalid.new(:stale_review) unless token.is_a?(String) && token.bytesize <= 200_000

    payload = verifier.verified(token, purpose: PURPOSE)
    unless payload.is_a?(Hash) && payload["actor_id"] == actor&.id && payload["session_id"] == Current.session&.id &&
        payload["shop_id"] == ActsAsTenant.current_tenant&.id && payload["draft_id"] == draft_id &&
        payload["version_id"].is_a?(Integer) && payload["legal_details"].is_a?(Hash) &&
        payload["fee_qualifications"].is_a?(Array) && payload["fingerprint"].is_a?(String)
      raise BillingWorkflow::Invalid.new(:stale_review)
    end

    check = lambda do |version:, customer:, issuer:, fiscal:, legal:, notes:, **|
      current = fingerprint(version:, customer:, issuer:, fiscal:, legal:, notes:)
      raise BillingWorkflow::Invalid.new(:stale_review) unless ActiveSupport::SecurityUtils.secure_compare(current, payload["fingerprint"])
    end
    BillingOriginalIssuanceWorkflow.send(:persist_original!) do
      BillingWorkflow.send(:issue_document!, actor:, draft_id:, version_id: payload.fetch("version_id"),
        request_key: payload.fetch("request_key"), legal_details: payload.fetch("legal_details").deep_symbolize_keys,
        fee_qualifications: payload.fetch("fee_qualifications").map(&:deep_symbolize_keys), review_check: check)
    end
  end

  def self.fingerprint(version:, customer:, issuer:, fiscal:, legal:, notes:)
    legal = legal.deep_dup.except("confirmed_at")
    payment = legal.fetch("payment").fetch("fresh_produce")
    payment.delete("issued_at")
    payment["late_approval"]&.delete("confirmed_at")
    data = {
      version_id: version.id, snapshot: version.snapshot, customer: customer.attributes,
      issuer: issuer.fetch(:snapshot), fiscal:, legal:, proof_state: proof_state(notes)
    }
    Digest::SHA256.hexdigest(ActiveSupport::JSON.encode(data))
  end
  private_class_method :fingerprint

  def self.proof_state(notes)
    ids = notes.map(&:id).sort
    {
      proofs: BillingB2bDeliveryProof.where(delivery_note_id: ids).order(:delivery_note_id, :id)
        .pluck(:id, :delivery_note_id, :blob_id),
      history: BillingB2bDeliveryProofEvent.where(delivery_note_id: ids).order(:id).pluck(:id, :proof_id, :action)
    }
  end
  private_class_method :proof_state

  def self.stable_payment(payment)
    payment.to_h.except(:issued_at)
  end
  private_class_method :stable_payment

  def self.verifier
    Rails.application.message_verifier(PURPOSE)
  end
  private_class_method :verifier
end

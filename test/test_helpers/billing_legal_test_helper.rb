module BillingLegalTestHelper
  def synthetic_billing_details(customer:, notes:, issuer_name: "Synthetic issuer")
    address = ActsAsTenant.with_tenant(customer.shop) do
      customer.professional_addresses.where(purpose: "billing", archived_at: nil).first ||
        customer.professional_addresses.create!(shop: customer.shop, purpose: "billing", address: "Synthetic billing address")
    end
    {
      issuer: { name: issuer_name, address: "Synthetic issuer address", billing_address: "Synthetic issuer address",
        siren: "123456789", siret: "12345678900001",
        vat_number: "FR00123456789", legal_form: "Synthetic company", registration: "Synthetic registration", capital: "1 000,00 €" },
      customer: { name: customer.name, address: "Synthetic customer address", siren: "987654321", billing_address_id: address.id },
      payment: { due_on: "2099-01-01",
        deadlines: notes.map { |note| { note_id: note.id, latest_due_on: "2099-01-01", validation_reference: "Synthetic evidence",
          source_terms_confirmed: note.snapshot.dig("professional", "payment_terms").present? ? true : nil } },
        discount: { kind: "none" }, late_penalty: { kind: "fixed_annual_rate", rate_percent: "10",
          validation_reference: "Synthetic terms" }, recovery_indemnity_cents: 4000 },
      operation: { category: "goods", domestic: true, vat_on_debits: false,
        deliveries: notes.map { |note| { note_id: note.id, address: "Synthetic delivery address",
          purchase_order_status: "none", purchase_order_references: [],
          fee: note.snapshot.fetch("fee_cents").positive? ? { kind: "accessory", description: "Synthétiques" } : nil } } },
      declarations: { transaction: "french_domestic_non_reverse_charge", customer_vat_number: nil, gaec: { status: "not_gaec" } },
      exemption_confirmations: notes.flat_map { |note| note.snapshot.fetch("items") }
        .select { |item| item["tax_treatment"] == "exempt" }.map { |item| item["tax_legal_reference"] }.uniq.map do |reference|
          { tax_legal_reference: reference, legal_mention: "Synthetic exemption", confirmed: true }
        end
    }
  end

  def synthetic_identity_confirmation(document)
    { issuer: document.legal_snapshot.fetch("issuer").deep_symbolize_keys,
      customer: document.legal_snapshot.fetch("customer").except("billing_address").deep_symbolize_keys }
  end
end

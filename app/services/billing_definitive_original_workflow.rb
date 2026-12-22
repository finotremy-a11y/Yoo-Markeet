class BillingDefinitiveOriginalWorkflow
  class Unavailable < StandardError; end

  def self.issue!(actor:, draft_id:, version_id:, request_key:, fee_qualifications: [], legal_details: nil)
    persist_test_original! do
      BillingWorkflow.send(:issue_document!, actor:, draft_id:, version_id:, request_key:, fee_qualifications:,
        legal_details:)
    end
  end

  def self.credit!(actor:, invoice_id:, lines:, expected:, request_key:, fees: [], identity_confirmation: nil,
      credit_intention: nil, declarations: nil)
    persist_test_original! do
      BillingWorkflow.send(:credit_document!, actor:, invoice_id:, lines:, expected:, request_key:, fees:,
        identity_confirmation:, credit_intention:, declarations:)
    end
  end

  def self.persist_test_original!(&create_document)
    raise Unavailable unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] == "1" && BillingFeature.enabled?

    BillingPgFileLab.send(:persist_definitive_original_for_test!, &create_document).document
  rescue BillingPgFileLab::Unavailable
    raise Unavailable
  end
  private_class_method :persist_test_original!
end

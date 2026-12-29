require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingOriginalIssuanceWorkflow
  class Unavailable < StandardError; end
  class AmbientTransaction < StandardError; end

  DEFINITIVE_FILE_KIND = "definitive_original_pdf"
  TEST_GUARD = "BILLING_DEFINITIVE_ORIGINAL_ISSUANCE_TEST"

  def self.issue!(actor:, draft_id:, version_id:, request_key:, fee_qualifications: [], legal_details: nil)
    persist_original! do
      BillingWorkflow.send(:issue_document!, actor:, draft_id:, version_id:, request_key:, fee_qualifications:,
        legal_details:)
    end
  end

  def self.replay_invoice!(actor:, draft_id:, version_id:, request_key:, fee_qualifications: [], legal_details: nil)
    persist_original! do
      BillingWorkflow.send(:issue_document!, actor:, draft_id:, version_id:, request_key:, fee_qualifications:,
        legal_details:, replay_only: true)
    end
  end

  def self.credit!(actor:, invoice_id:, lines:, expected:, request_key:, fees: [], identity_confirmation: nil,
      credit_intention: nil, declarations: nil)
    persist_original! do
      BillingWorkflow.send(:credit_document!, actor:, invoice_id:, lines:, expected:, request_key:, fees:,
        identity_confirmation:, credit_intention:, declarations:)
    end
  end

  def self.require_enabled!
    allowed = Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV[TEST_GUARD] == "1" && ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] == "1" && BillingFeature.enabled?
    raise Unavailable unless allowed

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise Unavailable, error.message
  end

  def self.verify_test_mark!(bytes)
    require "pdf/reader"

    pages = PDF::Reader.new(StringIO.new(bytes)).pages
    marker = I18n.t("billing_pdf.definitive_test_candidate")
    raise BillingDocumentFileArchive::InvalidFile if pages.empty? || pages.any? { |page| !page.text.include?(marker) }
  rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError
    raise BillingDocumentFileArchive::InvalidFile
  end

  def self.persist_original!(&create_document)
    require_enabled!
    raise AmbientTransaction if ActiveRecord::Base.connection.transaction_open?

    BillingDocument.transaction do
      require_enabled!
      document = create_document.call
      verify_original_invoice!(document) if document.kind == "credit"
      producer = lambda do |record|
        bytes = BillingDocumentPdf.render_test_definitive_candidate(document: record).pdf
        verify_test_mark!(bytes)
        bytes
      end
      file = BillingDocumentFileArchive.send(:persist!, document:, kind: DEFINITIVE_FILE_KIND, producer:)
      verify_test_mark!(file.verified_bytes!) unless document.previously_new_record?
      document
    end
  end
  private_class_method :persist_original!

  def self.verify_original_invoice!(document)
    invoice = document.original_invoice
    raise BillingDocumentFileArchive::MissingFile unless invoice&.kind == "invoice"

    file = BillingDocumentFile.find_by(billing_document: invoice, kind: DEFINITIVE_FILE_KIND)
    raise BillingDocumentFileArchive::MissingFile unless file

    verify_test_mark!(file.verified_bytes!)
  end
  private_class_method :verify_original_invoice!
end

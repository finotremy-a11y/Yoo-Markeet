require "digest"

class BillingPgFileLab
  MAX_BYTES = BillingDocumentFileArchive::MAX_BYTES
  TYPES = BillingDocumentFileArchive::TYPES
  WORKFLOW_ONLY_TYPES = %w[original_pdf synthetic_original_pdf definitive_original_pdf].freeze
  Result = Data.define(:document, :file)

  class Unavailable < StandardError; end
  InvalidFile = BillingDocumentFileArchive::InvalidFile
  FileTooLarge = BillingDocumentFileArchive::FileTooLarge
  MissingFile = BillingDocumentFileArchive::MissingFile
  IntegrityError = BillingDocumentFileArchive::IntegrityError
  class AmbientTransaction < StandardError; end

  def self.persist!(kind:, producer:)
    require_lab!
    raise ArgumentError if WORKFLOW_ONLY_TYPES.include?(kind)

    persist_document!(kind:, producer:) { yield }
  end

  def self.persist_synthetic_original!(&create_document)
    require_lab!
    producer = ->(document) { BillingDocumentPdf.render_synthetic_original(document:).pdf }
    persist_document!(kind: "synthetic_original_pdf", producer:, &create_document)
  end
  private_class_method :persist_synthetic_original!

  def self.persist_definitive_original_for_test!(&create_document)
    require_lab!
    raise Unavailable unless ENV["BILLING_DEFINITIVE_ORIGINAL_TEST"] == "1"

    producer = ->(document) { BillingDocumentPdf.render_test_definitive_candidate(document:).pdf }
    persist_document!(kind: "definitive_original_pdf", producer:, &create_document)
  end
  private_class_method :persist_definitive_original_for_test!

  def self.persist_document!(kind:, producer:)
    require_lab!
    raise AmbientTransaction if ActiveRecord::Base.connection.transaction_open?
    raise ArgumentError unless TYPES.key?(kind)

    BillingDocument.transaction do
      require_lab!
      document = yield
      file = BillingDocumentFileArchive.send(:persist!, document:, kind:, producer:)
      Result.new(document:, file:)
    end
  end
  private_class_method :persist_document!

  def self.read!(document:, kind:)
    require_lab!
    raise ArgumentError unless TYPES.key?(kind) && document.is_a?(BillingDocument) && document.persisted?
    raise Pundit::NotAuthorizedError unless Current.user && Current.session && ActsAsTenant.current_tenant

    scoped = -> { BillingDocumentPolicy::Scope.new(Current.user, BillingDocument).resolve.includes(original_invoice: :invoice_draft) }
    found = scoped.call.find(document.id)
    invoice = found.kind == "invoice" ? found : found.original_invoice
    raise ActiveRecord::RecordNotFound unless invoice&.invoice_draft

    InvoiceDraftAccessLock.read(draft: invoice.invoice_draft) do
      require_lab!
      locked = scoped.call.find(document.id)
      file = BillingDocumentFile.find_by!(billing_document: locked, kind:)
      file.verified_bytes!
    end
  end

  def self.validate!(bytes)
    BillingDocumentFileArchive.send(:validate!, bytes)
  end
  private_class_method :validate!

  def self.require_lab!
    raise Unavailable unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && BillingFeature.enabled?
  end
  private_class_method :require_lab!
end

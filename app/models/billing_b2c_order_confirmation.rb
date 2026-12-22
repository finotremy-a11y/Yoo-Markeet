require "digest"

class BillingB2cOrderConfirmation < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :actor, class_name: "User"

  before_update :prevent_changes
  before_destroy :prevent_changes

  def verified_bytes!
    raise OrderSubmission::InvalidConfirmation unless BillingB2cCheckoutContext.available?
    unless content.is_a?(String) && content.bytesize == byte_size &&
        ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(content), sha256)
      raise BillingDocumentFileArchive::IntegrityError
    end

    require "pdf/reader"
    begin
      pages = PDF::Reader.new(StringIO.new(content)).pages
    rescue PDF::Reader::MalformedPDFError, PDF::Reader::UnsupportedFeatureError
      raise BillingDocumentFileArchive::InvalidFile
    end
    if pages.empty? || pages.any? { |page| !page.text.include?(BillingB2cOrderConfirmationWorkflow::MARKER) }
      raise BillingDocumentFileArchive::InvalidFile
    end
    content
  end

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

require "digest"

class BillingDocumentFile < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document

  before_update :prevent_changes
  before_destroy :prevent_changes

  def verified_bytes!
    bytes = content
    unless bytes.is_a?(String) && bytes.bytesize == byte_size &&
        ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(bytes), sha256)
      raise BillingDocumentFileArchive::IntegrityError
    end
    bytes
  end

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

module ImmutableDocument
  extend ActiveSupport::Concern

  included do
    acts_as_tenant :shop
    belongs_to :invoice_draft
    before_update :prevent_document_changes
    before_destroy :prevent_document_changes
  end

  private
    def prevent_document_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

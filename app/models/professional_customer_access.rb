class ProfessionalCustomerAccess < ApplicationRecord
  include ProfessionalRecord

  PERMISSIONS = %i[can_order can_view_deliveries can_view_invoice_drafts].freeze
  belongs_to :user
  validates :user_id, uniqueness: { scope: :professional_customer_id }
  scope :active, -> { where(revoked_at: nil) }

  def allows?(permission)
    raise ArgumentError, "Unknown professional permission" unless PERMISSIONS.include?(permission)

    revoked_at.nil? && professional_customer.archived_at.nil? && user.active? && user.email_verified? && public_send(permission)
  end
end

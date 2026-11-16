# == Schema Information
#
# Table name: professional_customer_accesses
#
#  id                       :bigint           not null, primary key
#  can_order                :boolean          default(FALSE), not null
#  can_view_deliveries      :boolean          default(FALSE), not null
#  can_view_invoice_drafts  :boolean          default(FALSE), not null
#  revoked_at               :datetime
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  professional_customer_id :bigint           not null
#  shop_id                  :bigint           not null
#  user_id                  :bigint           not null
#
# Indexes
#
#  idx_on_professional_customer_id_0962c2cdd7                      (professional_customer_id)
#  index_professional_accesses_customer_user                       (professional_customer_id,user_id) UNIQUE
#  index_professional_customer_accesses_on_shop_id                 (shop_id)
#  index_professional_customer_accesses_on_user_id                 (user_id)
#  index_professional_customer_accesses_on_user_id_and_revoked_at  (user_id,revoked_at)
#
# Foreign Keys
#
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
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

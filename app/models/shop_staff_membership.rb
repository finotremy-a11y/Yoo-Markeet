# Durable link between a verified account and a shop, created only when an invitation is accepted.
# It never stores the invitation token or e-mail (MATRICE_CONSERVATION.md, lines 11 and 14).
class ShopStaffMembership < ApplicationRecord
  STATUSES = %w[active revoked].freeze

  acts_as_tenant :shop

  belongs_to :user
  belongs_to :revoked_by, class_name: "User", optional: true
  has_many :permissions, class_name: "ShopStaffPermission", dependent: :restrict_with_exception

  scope :active, -> { where(status: "active") }

  validates :status, inclusion: { in: STATUSES }
  validates :accepted_at, presence: true
  validates :user_id, uniqueness: { scope: :shop_id }
  validate :owner_is_not_staff

  def active?
    status == "active"
  end

  def permission_keys
    permissions.pluck(:permission)
  end

  private
    def owner_is_not_staff
      errors.add(:user, :invalid) if shop && shop.user_id == user_id
    end
end

# Durable link between a verified account and a shop, created only when an invitation is accepted.
# It never stores the invitation token or e-mail (MATRICE_CONSERVATION.md, lines 11 and 14).
# == Schema Information
#
# Table name: shop_staff_memberships
#
#  id            :bigint           not null, primary key
#  accepted_at   :datetime         not null
#  lock_version  :integer          default(0), not null
#  revoked_at    :datetime
#  status        :string           default("active"), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  revoked_by_id :bigint
#  shop_id       :bigint           not null
#  user_id       :bigint           not null
#
# Indexes
#
#  index_shop_staff_memberships_on_id_and_shop_id       (id,shop_id) UNIQUE
#  index_shop_staff_memberships_on_revoked_by_id        (revoked_by_id)
#  index_shop_staff_memberships_on_shop_id_and_user_id  (shop_id,user_id) UNIQUE
#  index_shop_staff_memberships_on_user_id_and_status   (user_id,status)
#
# Foreign Keys
#
#  fk_rails_...  (revoked_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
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

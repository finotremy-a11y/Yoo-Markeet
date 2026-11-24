# Closed list of collaborator permissions (PLAN_DEVELOPPEMENT.md, bloc 13, section 3).
# A missing row means refusal.
# == Schema Information
#
# Table name: shop_staff_permissions
#
#  id                       :bigint           not null, primary key
#  granted_at               :datetime         not null
#  permission               :string           not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  granted_by_id            :bigint           not null
#  shop_id                  :bigint           not null
#  shop_staff_membership_id :bigint           not null
#
# Indexes
#
#  index_shop_staff_permissions_on_granted_by_id              (granted_by_id)
#  index_shop_staff_permissions_on_membership_and_permission  (shop_staff_membership_id,permission) UNIQUE
#  index_shop_staff_permissions_on_shop_id                    (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([shop_staff_membership_id, shop_id] => shop_staff_memberships[id, shop_id])
#  fk_rails_...  (granted_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class ShopStaffPermission < ApplicationRecord
  KEYS = %w[catalog stock orders deliveries payments messaging communications group_offers
            professional_customers invoice_drafts exports staff].freeze
  REQUIREMENTS = { "invoice_drafts" => %w[professional_customers] }.freeze

  acts_as_tenant :shop

  belongs_to :shop_staff_membership
  belongs_to :granted_by, class_name: "User"

  validates :permission, inclusion: { in: KEYS }, uniqueness: { scope: :shop_staff_membership_id }
  validates :granted_at, presence: true
  validate :membership_belongs_to_shop
  validate :requirements_granted, on: :create

  def self.valid_set?(keys)
    keys = Array(keys).map(&:to_s)
    keys.all? { KEYS.include?(_1) } && REQUIREMENTS.all? { |key, required| keys.exclude?(key) || (required - keys).empty? }
  end

  private
    def membership_belongs_to_shop
      errors.add(:shop_staff_membership, :invalid) unless shop_staff_membership&.shop_id == shop_id
    end

    def requirements_granted
      required = REQUIREMENTS.fetch(permission, [])
      return if required.empty? || shop_staff_membership.nil?

      granted = shop_staff_membership.permissions.where(permission: required).pluck(:permission)
      errors.add(:permission, :invalid) unless (required - granted).empty?
    end
end

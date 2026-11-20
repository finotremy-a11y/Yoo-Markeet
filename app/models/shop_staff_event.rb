# Append-only history of collaborator access changes, kept 3 years (MATRICE_CONSERVATION.md, line 11).
# Invitations are referenced by a random UUID unrelated to their token; no e-mail or IP is stored.
class ShopStaffEvent < ApplicationRecord
  ACTIONS = %w[invited invitation_revoked invitation_expired accepted granted withdrawn revoked].freeze

  acts_as_tenant :shop

  belongs_to :actor, class_name: "User", optional: true
  belongs_to :subject_user, class_name: "User", optional: true
  belongs_to :shop_staff_membership, optional: true

  validates :action, inclusion: { in: ACTIONS }
  validates :permission, inclusion: { in: ShopStaffPermission::KEYS }, allow_nil: true
  validates :permission, presence: true, if: -> { action.in?(%w[granted withdrawn]) }
  validates :occurred_at, presence: true
  validates :actor, presence: true, unless: -> { action == "invitation_expired" }
  validate :membership_belongs_to_shop

  def readonly?
    persisted? || super
  end

  private
    def membership_belongs_to_shop
      return if shop_staff_membership.nil? || shop_staff_membership.shop_id == shop_id

      errors.add(:shop_staff_membership, :invalid)
    end
end

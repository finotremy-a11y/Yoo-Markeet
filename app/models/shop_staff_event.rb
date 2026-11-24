# Append-only history of collaborator access changes, kept 3 years (MATRICE_CONSERVATION.md, line 11).
# Invitations are referenced by a random UUID unrelated to their token; no e-mail or IP is stored.
# == Schema Information
#
# Table name: shop_staff_events
#
#  id                       :bigint           not null, primary key
#  action                   :string           not null
#  invitation_reference     :uuid
#  occurred_at              :datetime         not null
#  permission               :string
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  actor_id                 :bigint
#  shop_id                  :bigint           not null
#  shop_staff_membership_id :bigint
#  subject_user_id          :bigint
#
# Indexes
#
#  index_shop_staff_events_on_actor_id                  (actor_id)
#  index_shop_staff_events_on_invitation_reference      (invitation_reference)
#  index_shop_staff_events_on_shop_id_and_occurred_at   (shop_id,occurred_at)
#  index_shop_staff_events_on_shop_staff_membership_id  (shop_staff_membership_id)
#  index_shop_staff_events_on_subject_user_id           (subject_user_id)
#
# Foreign Keys
#
#  fk_rails_...  ([shop_staff_membership_id, shop_id] => shop_staff_memberships[id, shop_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (subject_user_id => users.id)
#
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

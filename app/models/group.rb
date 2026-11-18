# == Schema Information
#
# Table name: groups
#
#  id                         :bigint           not null, primary key
#  moderation_previous_status :string
#  name                       :string           not null
#  revision                   :integer          default(0), not null
#  status                     :string           default("forming"), not null
#  suspended_at               :datetime
#  suspension_reason          :string
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  fulfillment_point_id       :bigint
#  shop_id                    :bigint           not null
#
# Indexes
#
#  index_groups_on_fulfillment_point_id_and_shop_id  (fulfillment_point_id,shop_id)
#  index_groups_on_id_and_shop_id                    (id,shop_id) UNIQUE
#  index_groups_on_shop_id_and_status_and_id         (shop_id,status,id)
#
# Foreign Keys
#
#  fk_rails_...  ([fulfillment_point_id, shop_id] => fulfillment_points[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class Group < ApplicationRecord
  acts_as_tenant :shop

  STATUSES = %w[forming active suspended closed].freeze

  belongs_to :fulfillment_point, optional: true
  has_many :group_memberships, dependent: :restrict_with_error
  has_many :group_invitations, dependent: :restrict_with_error
  has_many :group_consents, dependent: :restrict_with_error
  has_many :group_events, dependent: :restrict_with_error
  has_many :group_notifications, dependent: :restrict_with_error
  has_many :group_requests, dependent: :restrict_with_error

  validates :name, presence: true, length: { maximum: 200 }
  validates :status, inclusion: { in: STATUSES }
  validates :revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :fulfillment_point_matches_shop
  validate :active_group_has_accepted_primary, if: :active?
  validate :suspension_fields_are_consistent

  scope :active_for_members, -> { where(status: "active") }

  def active?
    status == "active"
  end

  def primary_membership
    group_memberships.find_by(role: "primary")
  end

  private
    def fulfillment_point_matches_shop
      return if fulfillment_point.nil? || fulfillment_point.shop_id == shop_id

      errors.add(:fulfillment_point, :invalid)
    end

    def active_group_has_accepted_primary
      primary = group_memberships.detect { |membership| membership.role == "primary" } || group_memberships.find_by(role: "primary")
      errors.add(:base, :invalid) unless primary&.persisted? && primary.status.in?(%w[active suspended])
    end

    def suspension_fields_are_consistent
      return if (status == "suspended") == suspended_at.present?

      errors.add(:suspended_at, :invalid)
    end
end

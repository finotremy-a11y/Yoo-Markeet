# == Schema Information
#
# Table name: group_memberships
#
#  id                :bigint           not null, primary key
#  departure_reason  :string
#  joined_at         :datetime         not null
#  left_at           :datetime
#  role              :string           not null
#  status            :string           default("active"), not null
#  suspended_at      :datetime
#  suspension_reason :string
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  group_id          :bigint           not null
#  shop_id           :bigint           not null
#  user_id           :bigint           not null
#
# Indexes
#
#  index_group_memberships_on_group_id_and_user_id            (group_id,user_id) UNIQUE
#  index_group_memberships_on_id_and_shop_id                  (id,shop_id) UNIQUE
#  index_group_memberships_on_shop_id_and_user_id_and_status  (shop_id,user_id,status)
#  index_group_memberships_on_single_active_deputy            (group_id) UNIQUE WHERE (((role)::text = 'deputy'::text) AND ((status)::text = 'active'::text))
#  index_group_memberships_on_single_primary                  (group_id) UNIQUE WHERE ((role)::text = 'primary'::text)
#
# Foreign Keys
#
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class GroupMembership < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :group
  belongs_to :user

  validates :role, inclusion: { in: %w[member primary deputy] }
  validates :status, inclusion: { in: %w[active suspended left removed] }
  validates :joined_at, presence: true
  validates :departure_reason, length: { maximum: 500 }
  validate :group_and_user_are_eligible
  validate :departure_fields_match_status

  scope :active, -> { where(status: "active") }
  scope :administrators, -> { active.where(role: %w[primary deputy]) }

  def administrator?
    status == "active" && role.in?(%w[primary deputy])
  end

  private
    def group_and_user_are_eligible
      errors.add(:group, :invalid) unless group && group.shop_id == shop_id
      errors.add(:user, :invalid) unless user&.active? && user.email_verified?
    end

    def departure_fields_match_status
      departed = status.in?(%w[left removed])
      errors.add(:left_at, :invalid) if departed != left_at.present?
      errors.add(:suspended_at, :invalid) if (status == "suspended") != suspended_at.present?
    end
end

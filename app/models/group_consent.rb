# == Schema Information
#
# Table name: group_consents
#
#  id                   :bigint           not null, primary key
#  confirmation_channel :string           not null
#  confirmed_at         :datetime         not null
#  designated_email     :string           not null
#  designated_role      :string           not null
#  representative_name  :string           not null
#  representative_role  :string           not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  group_id             :bigint           not null
#  recorded_by_id       :bigint           not null
#  shop_id              :bigint           not null
#
# Indexes
#
#  index_group_consents_on_group_id_and_confirmed_at  (group_id,confirmed_at)
#  index_group_consents_on_group_id_and_shop_id       (group_id,shop_id)
#  index_group_consents_on_id_and_shop_id             (id,shop_id) UNIQUE
#  index_group_consents_on_shop_id                    (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (recorded_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class GroupConsent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :group
  belongs_to :recorded_by, class_name: "User"
  has_many :group_invitations, dependent: :restrict_with_error

  validates :representative_name, :representative_role, :designated_email, :designated_role,
    :confirmed_at, :confirmation_channel, presence: true
  validates :representative_name, :representative_role, :designated_role, length: { maximum: 200 }
  validates :designated_email, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :confirmation_channel, length: { maximum: 100 }
  validate :identities_match
  before_update :prevent_changes
  before_destroy :prevent_changes

  normalizes :designated_email, with: ->(email) { email&.strip&.downcase }

  private
    def identities_match
      errors.add(:group, :invalid) unless group && group.shop_id == shop_id
      errors.add(:recorded_by, :invalid) unless recorded_by&.seller? && recorded_by.shop&.id == shop_id
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

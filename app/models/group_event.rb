# == Schema Information
#
# Table name: group_events
#
#  id          :bigint           not null, primary key
#  event_data  :jsonb            not null
#  event_type  :string           not null
#  occurred_at :datetime         not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  actor_id    :bigint
#  group_id    :bigint           not null
#  shop_id     :bigint           not null
#
# Indexes
#
#  index_group_events_on_actor_id                         (actor_id)
#  index_group_events_on_group_id_and_occurred_at_and_id  (group_id,occurred_at,id)
#  index_group_events_on_group_id_and_shop_id             (group_id,shop_id)
#  index_group_events_on_id_and_shop_id                   (id,shop_id) UNIQUE
#  index_group_events_on_shop_id                          (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class GroupEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :group
  belongs_to :actor, class_name: "User", optional: true
  has_many :group_notifications, dependent: :restrict_with_error

  validates :event_type, presence: true, length: { maximum: 80 }
  validates :occurred_at, presence: true
  validate :changes_are_json_object
  validate :group_matches_shop
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def group_matches_shop
      errors.add(:group, :invalid) unless group && group.shop_id == shop_id
    end

    def changes_are_json_object
      errors.add(:event_data, :invalid) unless event_data.is_a?(Hash)
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

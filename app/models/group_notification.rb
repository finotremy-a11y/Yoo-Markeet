# == Schema Information
#
# Table name: group_notifications
#
#  id                    :bigint           not null, primary key
#  email_attempted_at    :datetime
#  email_attempts        :integer          default(0), not null
#  email_delivered_at    :datetime
#  email_status          :string           default("pending"), not null
#  email_suppressed_at   :datetime
#  kind                  :string           not null
#  last_email_error      :string
#  next_email_attempt_at :datetime
#  created_at            :datetime         not null
#  updated_at            :datetime         not null
#  group_event_id        :bigint           not null
#  group_id              :bigint           not null
#  recipient_id          :bigint           not null
#  shop_id               :bigint           not null
#
# Indexes
#
#  index_group_notifications_on_email_status_and_id   (email_status,id)
#  index_group_notifications_on_event_recipient_kind  (group_event_id,recipient_id,kind) UNIQUE
#  index_group_notifications_on_group_id_and_shop_id  (group_id,shop_id)
#  index_group_notifications_on_id_and_shop_id        (id,shop_id) UNIQUE
#  index_group_notifications_on_recipient_id          (recipient_id)
#  index_group_notifications_on_shop_id               (shop_id)
#  index_group_notifications_pending_email            (email_delivered_at,email_suppressed_at,next_email_attempt_at)
#
# Foreign Keys
#
#  fk_rails_...  ([group_event_id, shop_id] => group_events[id, shop_id])
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (recipient_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class GroupNotification < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :group
  belongs_to :group_event
  belongs_to :recipient, class_name: "User"

  validates :kind, presence: true, length: { maximum: 80 }
  validates :email_attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :identities_match
  before_update :only_allow_delivery_updates
  before_destroy :prevent_changes
  after_create :record_personal_notification

  scope :pending_email, ->(at = Time.current) {
    where(email_status: "pending", email_attempts: ...NotificationEmailAttempt::LIMIT, email_delivered_at: nil, email_suppressed_at: nil)
      .where("next_email_attempt_at IS NULL OR next_email_attempt_at <= ?", at)
  }

  private
    def record_personal_notification
      PersonalNotification.record!(user: recipient, kind: "group", source_key: "group_notification:#{id}")
    end

    def identities_match
      errors.add(:group_event, :invalid) unless group_event && group_event.group_id == group_id &&
        group_event.shop_id == shop_id
      errors.add(:group, :invalid) unless group && group.shop_id == shop_id
    end

    def only_allow_delivery_updates
      allowed = %w[email_delivered_at email_suppressed_at next_email_attempt_at email_attempts email_status email_attempted_at last_email_error updated_at]
      return if (changes_to_save.keys - allowed).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

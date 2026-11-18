# == Schema Information
#
# Table name: notification_email_reconciliation_events
#
#  id                            :bigint           not null, primary key
#  action                        :string           not null
#  attempt                       :integer          not null
#  previous_status               :string           not null
#  reason                        :string(500)      not null
#  resulting_status              :string           not null
#  source_kind                   :string           not null
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  actor_id                      :bigint           not null
#  group_notification_id         :bigint
#  message_notification_id       :bigint
#  moderation_notice_id          :bigint
#  order_notification_id         :bigint
#  service_notification_event_id :bigint
#  shop_id                       :bigint
#  source_id                     :bigint           not null
#
# Indexes
#
#  idx_on_group_notification_id_1f2a6d4ee0                     (group_notification_id)
#  idx_on_message_notification_id_eea063380e                   (message_notification_id)
#  idx_on_moderation_notice_id_3f14cae5b8                      (moderation_notice_id)
#  idx_on_order_notification_id_df447c9718                     (order_notification_id)
#  idx_on_service_notification_event_id_56e07ffebf             (service_notification_event_id)
#  index_notification_email_reconciliation_events_on_actor_id  (actor_id)
#  index_notification_email_reconciliation_events_on_shop_id   (shop_id)
#  index_notification_email_reconciliations_on_attempt         (source_kind,source_id,attempt) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (group_notification_id => group_notifications.id) ON DELETE => nullify
#  fk_rails_...  (message_notification_id => message_notifications.id) ON DELETE => nullify
#  fk_rails_...  (moderation_notice_id => moderation_notices.id) ON DELETE => nullify
#  fk_rails_...  (order_notification_id => order_notifications.id) ON DELETE => nullify
#  fk_rails_...  (service_notification_event_id => service_notification_events.id) ON DELETE => nullify
#  fk_rails_...  (shop_id => shops.id) ON DELETE => nullify
#
class NotificationEmailReconciliationEvent < ApplicationRecord
  belongs_to :actor, class_name: "User"
  belongs_to :shop, optional: true
  belongs_to :message_notification, optional: true
  belongs_to :moderation_notice, optional: true
  belongs_to :service_notification_event, optional: true
  belongs_to :order_notification, optional: true
  belongs_to :group_notification, optional: true

  validates :reason, presence: true, length: { maximum: 500 }
  validates :attempt, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :previous_status, inclusion: { in: %w[unknown] }
  validates :action, inclusion: { in: CommunicationDeliveryReconciliationEvent::ACTIONS }
  validate :validate_decision, on: :create
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def validate_decision
      associations = %i[message_notification moderation_notice service_notification_event order_notification group_notification]
      sources = associations.filter_map { |association| public_send(association) }
      expected = NotificationEmailSource::FAMILIES[source_kind]
      errors.add(:source_kind, :invalid) unless sources.one? && sources.first.class.name == expected &&
        sources.first.id == source_id
      status = action == "confirm_delivered" ? "sent" : "pending"
      errors.add(:resulting_status, :invalid) unless resulting_status == status
    end

    def prevent_changes
      throw :abort
    end
end

# == Schema Information
#
# Table name: personal_notifications
#
#  id                            :bigint           not null, primary key
#  kind                          :string           not null
#  read_at                       :datetime
#  source_key                    :string           not null
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  communication_recipient_id    :bigint
#  group_notification_id         :bigint
#  message_notification_id       :bigint
#  moderation_event_id           :bigint
#  order_notification_id         :bigint
#  security_event_id             :bigint
#  service_notification_event_id :bigint
#  user_id                       :bigint           not null
#
# Indexes
#
#  index_personal_notifications_on_communication_recipient_id     (communication_recipient_id)
#  index_personal_notifications_on_group_notification_id          (group_notification_id)
#  index_personal_notifications_on_message_notification_id        (message_notification_id)
#  index_personal_notifications_on_moderation_event_id            (moderation_event_id)
#  index_personal_notifications_on_order_notification_id          (order_notification_id)
#  index_personal_notifications_on_security_event_id              (security_event_id)
#  index_personal_notifications_on_service_notification_event_id  (service_notification_event_id)
#  index_personal_notifications_on_user_id                        (user_id)
#  index_personal_notifications_on_user_id_and_read_at            (user_id,read_at)
#  index_personal_notifications_on_user_id_and_source_key         (user_id,source_key) UNIQUE
#  personal_notifications_inbox                                   (user_id,created_at,id)
#
# Foreign Keys
#
#  fk_rails_...  (communication_recipient_id => communication_recipients.id) ON DELETE => cascade
#  fk_rails_...  (group_notification_id => group_notifications.id) ON DELETE => cascade
#  fk_rails_...  (message_notification_id => message_notifications.id) ON DELETE => cascade
#  fk_rails_...  (moderation_event_id => communication_moderation_events.id) ON DELETE => cascade
#  fk_rails_...  (order_notification_id => order_notifications.id) ON DELETE => cascade
#  fk_rails_...  (security_event_id => security_events.id) ON DELETE => cascade
#  fk_rails_...  (service_notification_event_id => service_notification_events.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
class PersonalNotification < ApplicationRecord
  SOURCES = {
    "order_notification" => "OrderNotification",
    "group_notification" => "GroupNotification",
    "message_notification" => "MessageNotification",
    "service_notification_event" => "ServiceNotificationEvent",
    "security_event" => "SecurityEvent",
    "moderation_event" => "CommunicationModerationEvent",
    "communication_recipient" => "CommunicationRecipient"
  }.freeze
  KINDS = %w[account security order delivery billing group stock message attachment_failure moderation_decision communication].freeze
  DELIVERY_KINDS = (OrderNotification::GROUP_DELIVERY_KINDS +
    %w[mark_ready dispatch deliver propose_fulfillment_change accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change fulfillment_change_confirmed report_fulfillment_incident]).freeze

  belongs_to :user
  SOURCES.each { |name, klass| belongs_to name.to_sym, class_name: klass, optional: true }

  validates :kind, inclusion: { in: KINDS }
  validates :source_key, presence: true, length: { maximum: 100 }
  validate :trusted_source_matches, on: :create
  before_create :inherit_source_timestamp
  before_update :only_read_marker_changes

  scope :unread, -> { where(read_at: nil) }

  def self.record!(user:, kind:, source_key:)
    name, identifier = source_key.to_s.split(":", 2)
    raise ArgumentError, "Unknown notification source" unless SOURCES.key?(name) && identifier&.match?(/\A[1-9]\d*\z/)
    raise ArgumentError, "Unknown notification kind" unless KINDS.include?(kind.to_s)

    notice = find_by(user:, source_key:) || create_or_find_by!(user:, source_key:) do |notice|
      notice.assign_attributes(kind: kind.to_s, "#{name}_id" => identifier.to_i)
    end
    raise ArgumentError, "Notification kind does not match source" unless notice.kind == kind.to_s

    notice
  end

  def self.order_kind(notification)
    return "billing" if %w[mark_paid correct_payment].include?(notification.kind)
    return "delivery" if DELIVERY_KINDS.include?(notification.kind)

    "order"
  end

  def source
    name = source_key.to_s.split(":", 2).first
    public_send(name) if SOURCES.key?(name)
  end

  def readable_by?(actor)
    return false unless actor&.id == user_id && actor.account_closed_at.nil?
    return false unless source
    return false if message_notification_id && source.app_status != "delivered"
    if kind == "attachment_failure"
      return true if source.message.shop_sender_first_name.nil?

      return MessagePolicy.new(actor, source.message).show?
    end
    return MessagePolicy.new(actor, source.message).show? if message_notification_id
    return CommunicationPolicy.new(actor, source.communication).show? if communication_recipient_id
    if service_notification_event_id && source.kind == "billing_incident"
      return BillingFeature.enabled? && source.billing_incident&.readable_by?(actor)
    end

    true
  end

  def mark_read!
    with_lock { update!(read_at: Time.current) unless read_at? }
  end

  private
    def inherit_source_timestamp
      self.created_at = source.created_at
    end

    def trusted_source_matches
      return errors.add(:source_key, :invalid) unless source

      expected_kind, recipient_id = case source
      when OrderNotification then [ self.class.order_kind(source), source.recipient_id ]
      when GroupNotification then [ "group", source.recipient_id ]
      when MessageNotification then [ source.attachment_failure? ? "attachment_failure" : "message", source.recipient_id ]
      when ServiceNotificationEvent then [ source.notification_kind, source.user_id ]
      when SecurityEvent then [ "security", source.subject_user_id ]
      when CommunicationModerationEvent then [ "moderation_decision", source.reviewable_by?(user) ? user_id : nil ]
      when CommunicationRecipient then [ "communication", source.channel == "app" ? source.user_id : nil ]
      end
      errors.add(:kind, :invalid) unless kind == expected_kind
      errors.add(:user, :invalid) unless recipient_id == user_id
    end

    def only_read_marker_changes
      throw :abort unless (changes_to_save.keys - %w[read_at updated_at]).empty?
    end
end

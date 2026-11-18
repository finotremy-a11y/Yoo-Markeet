# == Schema Information
#
# Table name: message_notifications
#
#  id                 :bigint           not null, primary key
#  app_decided_at     :datetime
#  app_status         :string           default("pending"), not null
#  attempts           :integer          default(0), not null
#  email_delivered_at :datetime
#  kind               :string           default("message"), not null
#  last_error_code    :string
#  next_attempt_at    :datetime
#  read_at            :datetime
#  status             :string           default("pending"), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  message_id         :bigint           not null
#  recipient_id       :bigint           not null
#
# Indexes
#
#  idx_on_status_next_attempt_at_id_19d01d472c                 (status,next_attempt_at,id)
#  index_message_notifications_on_message_id                   (message_id)
#  index_message_notifications_on_message_id_and_recipient_id  (message_id,recipient_id) UNIQUE
#  index_message_notifications_on_recipient_id                 (recipient_id)
#  message_notifications_pending_app                           (app_status,id) WHERE ((app_status)::text = 'pending'::text)
#
# Foreign Keys
#
#  fk_rails_...  (message_id => messages.id) ON DELETE => cascade
#  fk_rails_...  (recipient_id => users.id)
#
class MessageNotification < ApplicationRecord
  belongs_to :message
  belongs_to :recipient, class_name: "User"

  validates :status, inclusion: { in: %w[pending sending sent failed suppressed unknown] }
  validates :kind, inclusion: { in: %w[message attachment_failure] }
  validates :app_status, inclusion: { in: %w[pending delivered suppressed] }
  validate :failure_recipient_is_author
  before_validation :snapshot_app_decision, on: :create
  before_update :preserve_app_decision

  after_create :project_app!
  after_create_commit :enqueue_email

  def attachment_failure?
    kind == "attachment_failure"
  end

  def project_app!
    with_lock do
      return unless app_status == "pending"

      if !attachment_failure? && (!MessagePolicy.new(recipient, message).show? || !app_enabled?)
        update!(app_status: "suppressed", app_decided_at: Time.current)
        return
      end
      PersonalNotification.record!(user: recipient, kind:, source_key: "message_notification:#{id}")
      update!(app_status: "delivered", app_decided_at: Time.current)
    end
  end

  def self.record_attachment_failure!(message)
    create!(message:, recipient: message.author, kind: "attachment_failure")
  end

  def self.record!(message)
    conversation = message.conversation
    recipients = if conversation.scope_kind == "group"
      ActsAsTenant.with_tenant(conversation.shop) do
        User.where(id: conversation.group.group_memberships.active.select(:user_id))
          .or(User.where(id: conversation.shop.user_id))
      end
    else
      User.where(id: conversation.conversation_participants.where(revoked_at: nil).select(:user_id))
    end
    recipients.where.not(id: message.author_id).find_each do |recipient|
      next unless MessagePolicy.new(recipient, message).show?

      create!(message:, recipient:)
    end
  end

  private
    def app_enabled?
      return true if attachment_failure? || message.conversation.scope_kind != "group"

      NotificationPreferences.enabled?(user: recipient, category: "group_announcements", channel: "app")
    end

    def snapshot_app_decision
      self.app_status = app_enabled? ? "pending" : "suppressed"
      self.app_decided_at = app_status == "suppressed" ? Time.current : nil
    end

    def preserve_app_decision
      return unless will_save_change_to_app_status?
      return if app_status_in_database == "pending" && app_status.in?(%w[delivered suppressed])

      errors.add(:app_status, :invalid)
      throw :abort
    end

    def failure_recipient_is_author
      errors.add(:recipient, :invalid) if attachment_failure? && recipient_id != message&.author_id
    end

    def enqueue_email
      MessageNotificationEmailJob.perform_later(id)
    end
end

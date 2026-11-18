# == Schema Information
#
# Table name: order_notifications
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
#  order_event_id        :bigint           not null
#  order_id              :bigint           not null
#  recipient_id          :bigint
#  shop_id               :bigint           not null
#
# Indexes
#
#  index_order_notifications_on_email_status_and_id          (email_status,id)
#  index_order_notifications_on_event_recipient_kind         (order_event_id,recipient_id,kind) UNIQUE
#  index_order_notifications_on_order_event_id               (order_event_id)
#  index_order_notifications_on_order_id                     (order_id)
#  index_order_notifications_on_recipient_id                 (recipient_id)
#  index_order_notifications_on_recipient_id_and_created_at  (recipient_id,created_at)
#  index_order_notifications_on_shop_id                      (shop_id)
#  index_order_notifications_pending_email                   (next_email_attempt_at,id) WHERE ((email_delivered_at IS NULL) AND (email_suppressed_at IS NULL))
#
# Foreign Keys
#
#  fk_order_notifications_event_identity  ([order_event_id, shop_id, order_id] => order_events[id, shop_id, order_id]) ON DELETE => cascade
#  fk_rails_...                           ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...                           (recipient_id => users.id)
#  fk_rails_...                           (shop_id => shops.id)
#
class OrderNotification < ApplicationRecord
  acts_as_tenant :shop

  GROUP_DELIVERY_KINDS = %w[propose_group_delivery accept_group_delivery deny_group_delivery withdraw_group_delivery group_delivery_changed group_delivery_obsolete].freeze
  EVENT_KINDS = (%w[submit accept prepare mark_ready dispatch deliver refuse request_cancellation accept_cancellation deny_cancellation mark_paid correct_payment propose_price_change accept_price_change deny_price_change propose_fulfillment_change accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change report_fulfillment_incident] + GROUP_DELIVERY_KINDS).freeze
  REMINDER_KINDS = %w[order_reminder_24 order_unanswered_48 cancellation_reminder_24 cancellation_unanswered_48].freeze
  SUPPORT_KINDS = %w[order_unanswered_48 cancellation_unanswered_48].freeze
  KINDS = (EVENT_KINDS + REMINDER_KINDS + %w[fulfillment_change_confirmed]).freeze
  SELLER_KINDS = %w[submit request_cancellation accept_price_change deny_price_change accept_fulfillment_change deny_fulfillment_change accept_group_delivery deny_group_delivery order_reminder_24 cancellation_reminder_24].freeze

  belongs_to :order
  belongs_to :order_event
  belongs_to :recipient, class_name: "User"

  validates :kind, inclusion: { in: KINDS }
  validates :email_attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :identities_match
  before_update :only_allow_delivery_updates
  before_destroy :prevent_changes
  after_create :record_personal_notification

  scope :pending_email, ->(at = Time.current) {
    where(email_status: "pending", email_attempts: ...NotificationEmailAttempt::LIMIT, email_delivered_at: nil, email_suppressed_at: nil)
      .where("next_email_attempt_at IS NULL OR next_email_attempt_at <= ?", at)
  }

  def self.source_action_for(kind)
    case kind
    when "fulfillment_change_confirmed" then "accept_fulfillment_change"
    when "order_reminder_24", "order_unanswered_48" then "submit"
    when "cancellation_reminder_24", "cancellation_unanswered_48" then "request_cancellation"
    else kind
    end
  end

  def message
    text = I18n.t("order_notifications.#{kind}.body")
    if kind == "refuse"
      code = order_event.reason_code
      text += " #{I18n.t("order_notifications.refusal_reasons.#{code}")}"
      text += " #{order_event.reason}" if code == "other" && order_event.reason.present?
    elsif %w[deny_cancellation correct_payment report_fulfillment_incident].include?(kind) && order_event.reason.present?
      text += " #{order_event.reason}"
    elsif %w[propose_fulfillment_change accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change fulfillment_change_confirmed].include?(kind)
      proposal = order_event.order_fulfillment_proposal
      terms = proposal.proposed_fulfillment.fetch("point")
      text += " #{I18n.t("fulfillment.change_details", name: terms.fetch("name"), location: terms.fetch("location"),
        time: I18n.l(proposal.final_fulfillment_at.in_time_zone("Paris"), format: :short))}"
      text += " #{terms["instructions"]}" if terms["instructions"].present?
      text += " #{proposal.reason}"
      if %w[accept_fulfillment_change fulfillment_change_confirmed].include?(kind) &&
          order_event.from_status == "ready" && order_event.to_status == "preparing"
        text += " #{I18n.t("fulfillment.delivery_preparation_resumed")}"
      end
    elsif GROUP_DELIVERY_KINDS.include?(kind)
      point = order_event.operation.fetch("group_delivery_terms").fetch("point")
      time = Time.iso8601(order_event.operation.fetch("final_fulfillment_at"))
      text += " #{I18n.t("fulfillment.change_details", name: point.fetch("name"), location: point.fetch("location"),
        time: I18n.l(time.in_time_zone("Paris"), format: :short))}"
    elsif kind == "accept"
      fulfillment = order_event.operation["final_fulfillment"]
      confirmed_at = order_event.operation["final_fulfillment_at"]
      if fulfillment && confirmed_at
        point = fulfillment.fetch("point")
        text += " #{I18n.t("order_notifications.fulfillment_confirmation", time: confirmed_at,
          mode: point.fetch("mode"), name: point.fetch("name"), location: point.fetch("location"))}"
      end
    end
    if SUPPORT_KINDS.include?(kind)
      address = Rails.configuration.x.order_support_email
      text += " " + (address ? I18n.t("order_notifications.support_email", address: address) : I18n.t("order_notifications.support_unavailable"))
    end
    text
  end

  private
    def record_personal_notification
      PersonalNotification.record!(user: recipient, kind: PersonalNotification.order_kind(self),
        source_key: "order_notification:#{id}")
    end

    def identities_match
      errors.add(:order_event, :invalid) unless order_event && order && order_event.order_id == order.id &&
        order_event.shop_id == shop_id && order.shop_id == shop_id
      return unless order && order_event

      errors.add(:order_event, :invalid) unless order_event.action == self.class.source_action_for(kind)
      seller_kind = SELLER_KINDS.include?(kind)
      expected = seller_kind ? order.shop.user_id : order.user_id
      errors.add(:recipient, :invalid) unless recipient_id == expected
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

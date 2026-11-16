class OrderNotification < ApplicationRecord
  acts_as_tenant :shop

  EVENT_KINDS = %w[submit accept prepare mark_ready dispatch deliver refuse request_cancellation accept_cancellation deny_cancellation mark_paid correct_payment propose_price_change accept_price_change deny_price_change propose_fulfillment_change accept_fulfillment_change deny_fulfillment_change withdraw_fulfillment_change report_fulfillment_incident].freeze
  REMINDER_KINDS = %w[order_reminder_24 order_unanswered_48 cancellation_reminder_24 cancellation_unanswered_48].freeze
  SUPPORT_KINDS = %w[order_unanswered_48 cancellation_unanswered_48].freeze
  KINDS = (EVENT_KINDS + REMINDER_KINDS + %w[fulfillment_change_confirmed]).freeze
  SELLER_KINDS = %w[submit request_cancellation accept_price_change deny_price_change accept_fulfillment_change deny_fulfillment_change order_reminder_24 cancellation_reminder_24].freeze

  belongs_to :order
  belongs_to :order_event
  belongs_to :recipient, class_name: "User"

  validates :kind, inclusion: { in: KINDS }
  validates :email_attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :identities_match
  before_update :only_allow_delivery_updates
  before_destroy :prevent_changes

  scope :pending_email, ->(at = Time.current) {
    where(email_delivered_at: nil, email_suppressed_at: nil).where("next_email_attempt_at IS NULL OR next_email_attempt_at <= ?", at)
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
      allowed = %w[email_delivered_at email_suppressed_at next_email_attempt_at email_attempts last_email_error updated_at]
      return if (changes_to_save.keys - allowed).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

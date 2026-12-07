# Outbox row for one account e-mail sent to exactly one recipient.
# Rows are written by the caller's transaction with create!; nothing is sent implicitly.
# Delivery happens only through AccountMailDeliveryDispatchJob and AccountMailDeliveryJob,
# which are restricted to the test environment and synthetic addresses for now.
# Rows are never destroyed: retention is pending validation.
class AccountMailDelivery < ApplicationRecord
  class TransportUnavailable < StandardError; end
  class DeliveryUncertain < StandardError; end
  class DeliveryFailed < StandardError; end
  class EnqueueFailed < StandardError; end

  TOKEN_KINDS = %w[email_verification email_change_confirmation secondary_email_confirmation password_reset].freeze
  ALERT_KINDS = %w[email_change_alert email_change_completed secondary_email_alert secondary_email_added].freeze
  KINDS = (TOKEN_KINDS + ALERT_KINDS).freeze
  RECIPIENT_ROLES = {
    "email_verification" => %w[primary],
    "email_change_confirmation" => %w[pending_primary],
    "email_change_alert" => %w[primary secondary],
    "email_change_completed" => %w[former_primary secondary],
    "secondary_email_confirmation" => %w[pending_secondary],
    "secondary_email_alert" => %w[former_secondary primary],
    "secondary_email_added" => %w[primary secondary],
    "password_reset" => %w[primary]
  }.freeze
  DETAIL_KEYS = Hash.new([].freeze).merge(
    "email_change_alert" => %w[new_address],
    "email_change_completed" => %w[new_address],
    "secondary_email_alert" => %w[new_address]
  ).freeze
  STATUSES = %w[pending sending sent suppressed failed unknown].freeze
  TRANSITIONS = {
    "pending" => %w[sending],
    "sending" => %w[sent suppressed failed unknown]
  }.freeze
  SYNTHETIC_DOMAINS = %w[example.com example.net example.org].freeze
  UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  # Pending validation: a claimed row still "sending" after this delay becomes "unknown" and is never retried.
  SENDING_TIMEOUT = 15.minutes
  REDISPATCH_DELAY = 1.minute

  belongs_to :user

  serialize :details, coder: JSON
  encrypts :recipient, :token, :details
  attr_readonly :user_id, :request_key, :kind, :recipient_role, :recipient, :token, :token_digest, :details, :expires_at

  normalizes :recipient, with: ->(address) { address.strip.downcase }

  attribute :details, default: -> { {} }
  attribute :next_attempt_at, default: -> { Time.current }

  before_validation :assign_token_digest, on: :create

  validates :request_key, format: { with: UUID_FORMAT }
  validates :kind, inclusion: { in: KINDS }
  validates :recipient_role, inclusion: { in: ->(delivery) { RECIPIENT_ROLES.fetch(delivery.kind, []) } }
  validates :recipient, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :status, inclusion: { in: STATUSES }
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :last_error_code, length: { maximum: 100 }
  validate :token_matches_kind
  validate :details_match_kind
  validate :initial_state, on: :create
  validate :status_transition, on: :update
  before_destroy :prevent_destroy

  def self.digest(token)
    Digest::SHA256.hexdigest(token.to_s)
  end

  def self.transport_available?
    Rails.env.test? && Rails.configuration.x.account_mail_outbox_enabled == true &&
      ActionMailer::Base.delivery_method == :test && AccountMailer.delivery_method == :test &&
      AccountMailer.perform_deliveries == true
  end

  def self.transport_guard!
    raise TransportUnavailable, "Account mail outbox transport is disabled" unless transport_available?
    raise TransportUnavailable, "Account mail outbox must run outside a transaction" if connection.transaction_open?
  end

  def self.synthetic_address?(address)
    local, domain = address.to_s.downcase.split("@", 2)
    return false if local.blank? || domain.blank? || !address.to_s.match?(URI::MailTo::EMAIL_REGEXP)

    SYNTHETIC_DOMAINS.include?(domain) || (domain.end_with?(".test") && domain.length > ".test".length)
  end

  def self.recipient_guard!(address)
    raise TransportUnavailable, "Account mail outbox only accepts synthetic recipients" unless synthetic_address?(address)
  end

  def details=(value)
    super(value.is_a?(Hash) ? value.deep_stringify_keys : value)
  end

  def token_kind?
    TOKEN_KINDS.include?(kind)
  end

  # Returns nil when the row may be sent now, or the explicit suppression code.
  # Callers must hold the user and row locks. Alerts depend only on their snapshots.
  def suppression_reason(locked_user, at: Time.current)
    return "expired" if expires_at && expires_at <= at
    return unless token_kind?
    return "account_closed" if locked_user.account_closed_at.present?

    case kind
    when "email_verification"
      return "already_verified" if locked_user.email_verified?
      return "account_expired" unless locked_user.unverified_account_expires_at&.after?(at)

      request_reason(locked_user.email_verification_token_digest, locked_user.email_verification_token_expires_at,
        locked_user.email_address, at)
    when "email_change_confirmation"
      request_reason(locked_user.email_change_token_digest, locked_user.email_change_token_expires_at,
        locked_user.pending_email_address, at)
    when "secondary_email_confirmation"
      request_reason(locked_user.secondary_email_token_digest, locked_user.secondary_email_token_expires_at,
        locked_user.pending_secondary_email_address, at)
    when "password_reset"
      password_reset_reason(locked_user)
    end
  end

  # Earliest real deadline among the link and the account state; callers must hold the user lock.
  def link_deadline(locked_user)
    deadlines = [ expires_at ]
    case kind
    when "email_verification"
      deadlines += [ locked_user.email_verification_token_expires_at, locked_user.unverified_account_expires_at ]
    when "email_change_confirmation"
      deadlines << locked_user.email_change_token_expires_at
    when "secondary_email_confirmation"
      deadlines << locked_user.secondary_email_token_expires_at
    end
    deadlines.compact.min
  end

  def mail_delivery(locked_user)
    if token_kind?
      AccountMailer.with(recipient:, token:, expires_at: link_deadline(locked_user)).public_send("outbox_#{kind}")
    else
      AccountMailer.with(recipient:, **details.symbolize_keys).public_send("outbox_#{kind}")
    end
  end

  private
    def assign_token_digest
      self.token_digest = token.present? ? self.class.digest(token) : nil
    end

    def request_reason(user_digest, user_expires_at, address, at)
      return "request_replaced" unless user_digest.present? &&
        ActiveSupport::SecurityUtils.secure_compare(user_digest, token_digest.to_s)
      return "expired" unless user_expires_at&.after?(at)

      "recipient_changed" unless address.present? && address == recipient
    end

    def password_reset_reason(locked_user)
      return "account_ineligible" unless locked_user.active? && locked_user.email_verified? && !locked_user.platform_admin?
      return "recipient_changed" unless locked_user.email_address == recipient

      "token_invalid" unless User.find_by_token_for(:account_mail_password_reset, token)&.id == locked_user.id
    end

    def token_matches_kind
      if token_kind?
        errors.add(:token, :blank) if token.blank?
        errors.add(:expires_at, :blank) if expires_at.blank?
      elsif token.present? || token_digest.present?
        errors.add(:token, :present)
      end
    end

    def details_match_kind
      unless details.is_a?(Hash) && details.keys.sort == DETAIL_KEYS[kind].sort &&
          details.values.all? { |value| value.is_a?(String) && value.match?(URI::MailTo::EMAIL_REGEXP) && value.length <= 254 }
        errors.add(:details, :invalid)
      end
    end

    def initial_state
      unless status == "pending" && attempts.zero? && attempted_at.nil? && last_error_code.nil? && next_attempt_at.present?
        errors.add(:status, :invalid)
      end
    end

    def status_transition
      return unless will_save_change_to_status?

      from, to = status_change_to_be_saved
      errors.add(:status, :invalid) unless TRANSITIONS.fetch(from, []).include?(to)
    end

    def prevent_destroy
      throw :abort
    end
end

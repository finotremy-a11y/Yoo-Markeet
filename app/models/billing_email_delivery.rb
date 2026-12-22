class BillingEmailDelivery < ApplicationRecord
  acts_as_tenant :shop

  STATUSES = %w[pending simulating simulated_accepted simulated_unknown simulated_failed blocked].freeze
  UUID_FORMAT = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/
  ELIGIBILITY_REVIEW_BLOCKED = "eligibility:review_required"

  belongs_to :billing_document
  belongs_to :billing_document_file
  belongs_to :professional_customer
  belongs_to :professional_contact
  belongs_to :actor, class_name: "User"
  belongs_to :request_session, class_name: "Session", optional: true
  has_many :billing_email_delivery_events, dependent: :restrict_with_exception
  has_one :billing_local_simulation, dependent: :restrict_with_exception
  attr_readonly :correlation_id, :request_session_id, :shop_context_version, :recipient_confirmed_at

  validates :request_key, presence: true, format: { with: UUID_FORMAT }, uniqueness: { scope: :shop_id }
  validates :recipient_digest, presence: true, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :status, inclusion: { in: STATUSES }
  validates :last_error_code, length: { maximum: 100 }
  validate :eligibility_is_an_object

  def eligibility_review_blocked_before_attempt?
    status == "blocked" && last_error_code == ELIGIBILITY_REVIEW_BLOCKED && attempted_at.nil? &&
      resend_email_id.nil? && !billing_email_delivery_events.exists? &&
      BillingIncident.exists?(billing_email_delivery_id: id, kind: "eligibility_expired")
  end

  def reconciliation_required?
    return true if %w[simulating simulated_unknown].include?(status)

    types = billing_email_delivery_events.distinct.pluck(:event_type)
    (types.include?("email.failed") && (types & %w[email.sent email.delivered email.opened]).any?) ||
      (types.include?("email.bounced") && (types & %w[email.delivered email.opened]).any?)
  end

  private
    def eligibility_is_an_object
      errors.add(:eligibility, :invalid) unless eligibility.is_a?(Hash)
    end
end

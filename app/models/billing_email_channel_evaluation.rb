class BillingEmailChannelEvaluation < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_document
  belongs_to :billing_email_delivery
  belongs_to :professional_customer
  belongs_to :professional_contact
  belongs_to :billing_email_consent_event, optional: true

  before_create :require_test_gate
  validates :stage, inclusion: { in: %w[request pre_transport] }
  validates :decision, inclusion: { in: %w[allowed blocked] }
  validates :policy_version, presence: true
  validates :recipient_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validate :decision_details

  def self.pretransport_blocked?(delivery)
    exists?(billing_email_delivery: delivery, stage: "pre_transport", decision: "blocked")
  end

  private
    def require_test_gate
      raise BillingEmailConsentWorkflow::Unavailable unless BillingEmailLab.enabled?
    end

    def decision_details
      if decision == "allowed"
        errors.add(:reason_code, :invalid) if reason_code.present?
        errors.add(:billing_email_consent_event, :blank) unless billing_email_consent_event
      elsif decision == "blocked"
        errors.add(:reason_code, :blank) if reason_code.blank?
      end
    end
end

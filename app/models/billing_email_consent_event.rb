class BillingEmailConsentEvent < ApplicationRecord
  acts_as_tenant :shop

  SCOPES = %w[invoice credit invoice_and_credit].freeze
  EVENT_TYPES = %w[granted withdrawn].freeze
  VALIDITY_KINDS = %w[no_expiry expires].freeze

  belongs_to :professional_customer
  belongs_to :professional_contact
  belongs_to :recorded_by, class_name: "User"
  belongs_to :evidence_verified_by, class_name: "User", optional: true

  before_create :require_test_gate
  validates :recipient_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :document_scope, inclusion: { in: SCOPES }
  validates :event_type, inclusion: { in: EVENT_TYPES }
  validates :request_key, presence: true, uniqueness: { scope: :shop_id }
  validate :event_details

  def self.latest_for(shop_id:, customer_id:, contact_id:, recipient_digest:, document_kind:)
    scopes = [ document_kind, "invoice_and_credit" ]
    where(shop_id:, professional_customer_id: customer_id, professional_contact_id: contact_id,
      recipient_digest:, document_scope: scopes).order(effective_at: :desc, id: :desc).first
  end

  private
    def require_test_gate
      raise BillingEmailConsentWorkflow::Unavailable unless BillingEmailLab.enabled?
    end

    def event_details
      if event_type == "granted"
        errors.add(:consented_at, :blank) unless consented_at
        errors.add(:consent_text_version, :blank) if consent_text_version.blank?
        errors.add(:evidence_reference, :blank) if evidence_reference.blank?
        errors.add(:evidence_verified_at, :blank) unless evidence_verified_at
        errors.add(:evidence_verified_by, :blank) unless evidence_verified_by
        errors.add(:effective_at, :invalid) if consented_at && effective_at != consented_at
        errors.add(:consented_at, :invalid) if consented_at && consented_at > Time.current
        errors.add(:evidence_verified_at, :invalid) if evidence_verified_at && consented_at && evidence_verified_at < consented_at
        errors.add(:validity_kind, :inclusion) unless VALIDITY_KINDS.include?(validity_kind)
        if validity_kind == "expires"
          errors.add(:valid_until, :invalid) unless valid_until && consented_at && valid_until > consented_at
        elsif validity_kind == "no_expiry"
          errors.add(:valid_until, :invalid) if valid_until
        end
      elsif event_type == "withdrawn"
        errors.add(:consented_at, :invalid) if consented_at
        errors.add(:validity_kind, :invalid) if validity_kind
        errors.add(:valid_until, :invalid) if valid_until
        errors.add(:consent_text_version, :invalid) if consent_text_version
        errors.add(:evidence_reference, :invalid) if evidence_reference
        errors.add(:evidence_verified_at, :invalid) if evidence_verified_at
        errors.add(:evidence_verified_by, :invalid) if evidence_verified_by_id
      end
    end
end

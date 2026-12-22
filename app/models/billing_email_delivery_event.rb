class BillingEmailDeliveryEvent < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :billing_email_delivery

  TYPES = %w[email.sent email.delivered email.opened email.bounced email.failed].freeze

  validates :provider_event_id, :provider_email_id, presence: true, length: { maximum: 255 }
  validates :provider_event_id, uniqueness: true
  validates :event_type, inclusion: { in: TYPES }
  validates :payload_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :occurred_at, presence: true

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

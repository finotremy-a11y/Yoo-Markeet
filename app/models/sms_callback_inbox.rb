# == Schema Information
#
# Table name: sms_callback_inboxes
#
#  id                 :bigint           not null, primary key
#  correlation_digest :string
#  disposition        :string           default("received"), not null
#  error_code         :string
#  event_digest       :string           not null
#  origin_digest      :string           not null
#  provider_reference :string
#  provider_status    :string           not null
#  received_at        :datetime         not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  sms_attempt_id     :bigint
#
# Indexes
#
#  index_sms_callback_inboxes_on_event_digest                    (event_digest) UNIQUE
#  index_sms_callback_inboxes_on_origin_digest                   (origin_digest)
#  index_sms_callback_inboxes_on_sms_attempt_id                  (sms_attempt_id)
#  index_sms_callback_inboxes_on_sms_attempt_id_and_received_at  (sms_attempt_id,received_at)
#
# Foreign Keys
#
#  fk_rails_...  (sms_attempt_id => sms_attempts.id)
#
class SmsCallbackInbox < ApplicationRecord
  DISPOSITIONS = %w[received applied stale unmatched contradiction].freeze
  PROVIDER_STATUSES = %w[accepted queued sending sent delivered undelivered failed canceled].freeze

  belongs_to :sms_attempt, optional: true

  validates :event_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :origin_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :correlation_digest, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true
  validates :provider_reference, format: { with: /\ASM[0-9a-fA-F]{32}\z/ }
  validates :provider_status, inclusion: { in: PROVIDER_STATUSES }
  validates :error_code, format: { with: /\A[0-9]{1,10}\z/ }, allow_nil: true
  validates :disposition, inclusion: { in: DISPOSITIONS }
  validates :received_at, presence: true

  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

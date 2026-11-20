# == Schema Information
#
# Table name: sms_attempts
#
#  id                        :bigint           not null, primary key
#  callback_token_digest     :string
#  claimed_at                :datetime
#  claimed_by                :string
#  completed_at              :datetime
#  contact_revision          :integer          not null
#  emitted_at                :datetime
#  idempotency_key           :string           not null
#  operation                 :string           not null
#  phone_digest              :string           not null
#  provider_reference        :string
#  provider_status           :string
#  request_digest            :string
#  status                    :string           default("reserved"), not null
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  related_attempt_id        :bigint
#  sms_budget_reservation_id :bigint           not null
#  user_id                   :bigint           not null
#  user_phone_contact_id     :bigint           not null
#
# Indexes
#
#  index_sms_attempts_on_callback_token_digest      (callback_token_digest) UNIQUE WHERE (callback_token_digest IS NOT NULL)
#  index_sms_attempts_on_idempotency_key            (idempotency_key) UNIQUE
#  index_sms_attempts_on_related_attempt_id         (related_attempt_id)
#  index_sms_attempts_on_sms_budget_reservation_id  (sms_budget_reservation_id)
#  index_sms_attempts_on_user_id                    (user_id)
#  index_sms_attempts_on_user_id_and_created_at     (user_id,created_at)
#  index_sms_attempts_on_user_phone_contact_id      (user_phone_contact_id)
#  index_sms_attempts_unique_budget_owner           (sms_budget_reservation_id) UNIQUE WHERE ((operation)::text <> 'verification_check'::text)
#  index_sms_attempts_unique_message_reference      (provider_reference) UNIQUE WHERE ((provider_reference)::text ~~ 'SM%'::text)
#
# Foreign Keys
#
#  fk_rails_...  (related_attempt_id => sms_attempts.id)
#  fk_rails_...  (sms_budget_reservation_id => sms_budget_reservations.id)
#  fk_rails_...  (user_id => users.id)
#  fk_rails_...  (user_phone_contact_id => user_phone_contacts.id)
#
class SmsAttempt < ApplicationRecord
  OPERATIONS = %w[verification_start verification_check delivery].freeze
  STATUSES = %w[reserved claimed uncertain pending approved accepted queued sending sent delivered undelivered failed canceled rejected cancelled reconciled contradiction].freeze
  PROVIDER_STATUSES = %w[pending approved accepted queued sending sent delivered undelivered failed canceled].freeze
  TERMINAL_STATUSES = %w[delivered undelivered failed canceled rejected cancelled reconciled].freeze

  belongs_to :user
  belongs_to :user_phone_contact
  belongs_to :sms_budget_reservation
  belongs_to :related_attempt, class_name: "SmsAttempt", optional: true
  has_many :sms_callback_inboxes, dependent: :restrict_with_exception
  has_many :sms_delivery_reconciliation_events, dependent: :restrict_with_exception

  validates :operation, inclusion: { in: OPERATIONS }
  validates :status, inclusion: { in: STATUSES }
  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :contact_revision, numericality: { only_integer: true, greater_than: 0 }
  validates :phone_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validates :request_digest, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true
  validates :callback_token_digest, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true
  validates :provider_reference, format: { with: /\A(?:SM|VE)[0-9a-fA-F]{32}\z/ }, allow_nil: true
  validates :provider_status, inclusion: { in: PROVIDER_STATUSES }, allow_nil: true
  validate :callback_token_matches_operation
  validate :contact_matches_user_and_revision
  validate :related_attempt_matches_contact
  validate :verification_reservation_matches_challenge

  before_update :prevent_identity_changes
  before_destroy :prevent_changes

  private
    def callback_token_matches_operation
      valid = operation == "delivery" ? callback_token_digest.present? : callback_token_digest.blank?
      errors.add(:callback_token_digest, :invalid) unless valid
    end

    def contact_matches_user_and_revision
      return unless user_phone_contact
      return if user_id == user_phone_contact.user_id && contact_revision == user_phone_contact.revision
      return unless new_record?

      errors.add(:user_phone_contact, :invalid)
    end

    def related_attempt_matches_contact
      return unless related_attempt
      return if related_attempt.operation == "verification_start" &&
        related_attempt.user_id == user_id &&
        related_attempt.user_phone_contact_id == user_phone_contact_id &&
        related_attempt.contact_revision == contact_revision

      errors.add(:related_attempt, :invalid)
    end

    def verification_reservation_matches_challenge
      return if operation != "verification_check" && related_attempt_id.nil?
      return if operation == "verification_check" && related_attempt &&
        sms_budget_reservation_id == related_attempt.sms_budget_reservation_id

      errors.add(:sms_budget_reservation, :invalid)
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end

    def prevent_identity_changes
      protected_fields = %w[user_id user_phone_contact_id sms_budget_reservation_id related_attempt_id operation
        idempotency_key contact_revision phone_digest request_digest callback_token_digest]
      return unless (changes.keys & protected_fields).any?

      errors.add(:base, :invalid)
      throw :abort
    end
end

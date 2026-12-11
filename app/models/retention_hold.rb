# == Schema Information
#
# Table name: retention_holds
#
#  id           :bigint           not null, primary key
#  placed_at    :datetime         not null
#  reason       :string           not null
#  record_type  :string           not null
#  released_at  :datetime
#  created_at   :datetime         not null
#  updated_at   :datetime         not null
#  placed_by_id :bigint
#  record_id    :bigint           not null
#
# Indexes
#
#  index_retention_holds_on_active_record  (record_type,record_id) WHERE (released_at IS NULL)
#  index_retention_holds_on_placed_by_id   (placed_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (placed_by_id => users.id)
#
# Legal or security hold (dispute, contest, incident) that suspends retention purges for one record.
class RetentionHold < ApplicationRecord
  REDACTED_REASON = "[redacted]".freeze
  RECORD_TYPES = %w[SellerApplication AccountAssistanceRequest SecurityEvent PlatformAdminAccessLog ProductReport ProductModerationReview ProductModerationEvent ProductModerationResolution Order Conversation Message MessageReport CommunicationModerationEvent ModerationReviewRequest PlatformExportAuthorization].freeze

  belongs_to :placed_by, class_name: "User"

  validates :record_type, inclusion: { in: RECORD_TYPES }
  validates :record_id, :placed_at, presence: true
  validates :reason, presence: true, length: { maximum: 500 }

  scope :active, -> { where(released_at: nil) }

  def self.place!(record:, reason:, actor:)
    raise ArgumentError, "Unsupported retention hold record" unless RECORD_TYPES.include?(record.class.name)
    authorize_tenant_record!(record) if record.respond_to?(:shop_id)

    transaction do
      authorize!(actor, lock: true)
      record.with_lock do
        create!(record_type: record.class.name, record_id: record.id, reason: reason.to_s.strip, placed_by: actor, placed_at: Time.current)
      end
    end
  end

  def self.held_ids(record_type)
    active.where(record_type:).pluck(:record_id)
  end

  def release!(actor:)
    self.class.transaction do
      self.class.authorize!(actor, lock: true)
      record = record_type.constantize.find(record_id)
      self.class.authorize_tenant_record!(record) if record.respond_to?(:shop_id)
      record.with_lock do
        lock!
        update!(released_at: Time.current) if released_at.nil?
        if record.is_a?(Order) && record.anonymized_at?
          self.class.where(id: id).update_all(placed_by_id: nil, reason: REDACTED_REASON)
          reload
        end
      end
    end
  end

  def self.authorize!(actor, lock: false)
    users = lock ? User.lock : User
    sessions = lock ? Session.lock : Session
    admin = users.find_by(id: actor&.id)
    session = sessions.find_by(id: Current.session&.id, user_id: admin&.id)
    now = Time.current
    unless admin&.active? && admin.platform_admin? && session&.mfa_verified_at.present? &&
        session.created_at > now - Session::ADMIN_MAX_AGE &&
        (session.last_activity_at || session.created_at) > now - Session::ADMIN_IDLE_TIMEOUT
      raise SecurityError, "A verified platform administrator session is required"
    end
  end

  def self.authorize_tenant_record!(record)
    raise SecurityError, "The record tenant is required" unless ActsAsTenant.current_tenant&.id == record.shop_id
  end
end

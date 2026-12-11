class PlatformExportAuthorizationEvent < ApplicationRecord
  acts_as_tenant :shop

  ACTOR_TYPES = %w[user system].freeze
  ACTIONS = %w[submission decision expiration revocation reservation result review resolution closure].freeze

  belongs_to :shop
  belongs_to :platform_export_authorization, inverse_of: :events
  belongs_to :platform_export_attempt, optional: true, inverse_of: :events
  belongs_to :actor, class_name: "User", optional: true

  validates :actor_type, :action, :occurred_at, :scope_digest, :evidence_version, :evidence, presence: true
  validates :actor_type, inclusion: { in: ACTOR_TYPES }
  validates :action, inclusion: { in: ACTIONS }
  validates :evidence_version, numericality: { only_integer: true, greater_than: 0 }
  validates :scope_digest, :actor_reference, format: { with: /\A[0-9a-f]{64}\z/ }, allow_nil: true
  validate :actor_reference_is_pseudonymous
  validate :user_actor_is_present, on: :create

  def self.actor_reference_for(actor:, authorization:)
    key = Rails.application.key_generator.generate_key("platform-export-actor-reference", 32)
    OpenSSL::HMAC.hexdigest("SHA256", key, "#{authorization.id}:#{actor.id}:#{actor.created_at.to_i}")
  end

  private
    def actor_reference_is_pseudonymous
      valid_user_actor = actor_type == "user" && actor_reference.present? && actor_role.present?
      valid_system_actor = actor_type == "system" && actor_reference.nil? && actor_role.nil? && actor_id.nil?
      return if valid_user_actor || valid_system_actor

      errors.add(:base, :invalid)
    end

    def user_actor_is_present
      errors.add(:actor, :blank) if actor_type == "user" && actor_id.blank?
    end
end

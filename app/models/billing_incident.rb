# == Schema Information
#
# Table name: billing_incidents
#
#  id                        :bigint           not null, primary key
#  kind                      :string           not null
#  opened_at                 :datetime         not null
#  resolution_reason         :string(500)
#  resolved_at               :datetime
#  created_at                :datetime         not null
#  updated_at                :datetime         not null
#  billing_email_delivery_id :bigint
#  billing_issuer_id         :bigint
#  resolved_by_id            :bigint
#  shop_id                   :bigint           not null
#
class BillingIncident < ApplicationRecord
  class Unavailable < StandardError; end

  acts_as_tenant :shop

  KINDS = %w[eligibility_expired delivery_uncertain job_failed accounting_closure_unknown].freeze
  DELIVERY_KINDS = (KINDS - [ "accounting_closure_unknown" ]).freeze

  belongs_to :billing_email_delivery, optional: true
  belongs_to :billing_issuer, optional: true
  belongs_to :resolved_by, class_name: "User", optional: true
  has_many :service_notification_events, dependent: :restrict_with_exception

  validates :kind, inclusion: { in: KINDS }
  validates :opened_at, presence: true
  scope :open, -> { where(resolved_at: nil) }
  after_create_commit :log_opened
  after_update_commit :log_resolution, if: :saved_change_to_resolved_at?

  def self.record_delivery!(kind:, delivery:)
    require_enabled!
    raise ArgumentError unless DELIVERY_KINDS.include?(kind) && delivery.is_a?(BillingEmailDelivery)
    raise SecurityError unless ActsAsTenant.current_tenant&.id == delivery.shop_id

    record_open!(shop: delivery.shop, kind:, billing_email_delivery_id: delivery.id)
  end

  def self.record_issuer!(shop:, issuer_id:)
    require_enabled!
    raise SecurityError unless ActsAsTenant.current_tenant&.id == shop.id

    record_open!(shop:, kind: "accounting_closure_unknown", billing_issuer_id: issuer_id)
  end

  def self.record_open!(shop:, kind:, **source)
    transaction do
      shop.lock!
      incident = create_or_find_by!(shop:, kind:, resolved_at: nil, **source) do |record|
        record.opened_at = Time.current
      end
      incident.notify_owner!
      incident
    end
  end
  private_class_method :record_open!

  def notify_owner!
    self.class.require_enabled!
    owner = shop.user
    unless owner.active? && owner.seller? && shop.closed_at.nil?
      Rails.logger.warn("billing_incident_no_authorized_owner shop_id=#{shop.id} incident_id=#{id}")
      return
    end

    ServiceNotificationEvent.record_billing_incident!(incident: self, user: owner)
  end

  def readable_by?(user)
    user&.active? && user.seller? && shop.closed_at.nil? && shop.user_id == user.id
  end

  def validate_tenant_association?(association)
    association.name == :billing_issuer ? false : super
  end

  def self.require_enabled!
    raise Unavailable unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && BillingFeature.enabled?
  end

  private
    def log_opened
      Rails.logger.info("billing_incident_opened shop_id=#{shop_id} incident_id=#{id} kind=#{kind}")
    end

    def log_resolution
      Rails.logger.info("billing_incident_resolved shop_id=#{shop_id} incident_id=#{id}") if resolved_at?
    end
end

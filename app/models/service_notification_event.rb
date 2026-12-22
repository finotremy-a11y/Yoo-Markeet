# == Schema Information
#
# Table name: service_notification_events
#
#  id                   :bigint           not null, primary key
#  email_attempted_at   :datetime
#  email_attempts       :integer          default(0), not null
#  email_status         :string           default("not_applicable"), not null
#  event_key            :string           not null
#  kind                 :string           not null
#  last_error_code      :string
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  billing_incident_id  :bigint
#  product_inventory_id :bigint
#  shop_id              :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  index_service_events_billing_incident_fk         (billing_incident_id,shop_id)
#  index_service_events_billing_incident_recipient   (billing_incident_id,user_id) UNIQUE WHERE billing_incident_id IS NOT NULL
#  index_service_notification_events_on_email_status_and_id   (email_status,id)
#  index_service_notification_events_on_event_key             (event_key) UNIQUE
#  index_service_notification_events_on_product_inventory_id  (product_inventory_id)
#  index_service_notification_events_on_user_id               (user_id)
#
# Foreign Keys
#
#  fk_service_events_billing_incident  ([billing_incident_id, shop_id] => billing_incidents.[id, shop_id])
#  fk_rails_...  (product_inventory_id => product_inventories.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
class ServiceNotificationEvent < ApplicationRecord
  KINDS = %w[email_verification_requested email_change_requested secondary_email_requested password_reset_requested password_changed stock_low billing_incident].freeze
  ACCOUNT_PURPOSES = {
    "email_verification" => "email_verification_requested",
    "email_change" => "email_change_requested",
    "secondary_email" => "secondary_email_requested",
    "password_reset" => "password_reset_requested"
  }.freeze

  belongs_to :user
  belongs_to :product_inventory, optional: true
  belongs_to :shop, optional: true
  belongs_to :billing_incident, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :event_key, presence: true, length: { maximum: 160 }
  validates :email_status, inclusion: { in: %w[not_applicable pending sending sent failed suppressed unknown] }
  validate :stock_source_matches
  before_update :only_delivery_changes
  after_create :record_personal_notification
  after_create_commit :enqueue_email

  def notification_kind
    return "billing" if kind == "billing_incident"
    return "stock" if kind == "stock_low"
    return "security" if kind.start_with?("password")

    "account"
  end

  def self.record_account!(user:, kind:, event_key:)
    raise ArgumentError unless (KINDS - %w[stock_low billing_incident]).include?(kind.to_s)

    event = create_or_find_by!(event_key:) do |event|
      event.assign_attributes(user:, kind:, email_status: kind.to_s == "password_changed" ? "pending" : "not_applicable")
    end
    raise ArgumentError unless event.user_id == user.id && event.kind == kind.to_s

    event
  end

  def self.record_stock!(inventory:, event_key:, user: inventory.shop.user)
    event = create_or_find_by!(event_key:) do |event|
      event.assign_attributes(user:, product_inventory: inventory, kind: "stock_low", email_status: "pending")
    end

    raise ArgumentError unless event.product_inventory_id == inventory.id && event.user_id == user.id

    event
  end

  def self.record_billing_incident!(incident:, user:)
    raise ArgumentError unless incident.readable_by?(user)

    event = create_or_find_by!(event_key: "billing_incident:#{incident.id}:user:#{user.id}") do |record|
      record.assign_attributes(user:, shop_id: incident.shop_id, billing_incident: incident,
        kind: "billing_incident", email_status: "not_applicable")
    end
    raise ArgumentError unless event.user_id == user.id && event.billing_incident_id == incident.id &&
      event.shop_id == incident.shop_id && event.kind == "billing_incident"

    event
  end

  # One event per recipient when the threshold is crossed: the owner (unchanged key) and every active
  # collaborator holding `stock` at that moment (bloc 13). StockLowNotificationJob checks the right again
  # before sending, so a right withdrawn in between suppresses the email.
  def self.record_stock_alerts!(inventory:, event_key:)
    shop = inventory.shop
    staff = ActsAsTenant.with_tenant(shop) do
      ShopStaffMembership.active.joins(:permissions).where(shop_staff_permissions: { permission: "stock" })
        .includes(:user).order(:id).map(&:user)
    end
    [ record_stock!(inventory:, event_key:) ] + staff.filter_map do |user|
      next unless ShopAccess.staff_allows?(user:, shop:, permission: :stock)

      record_stock!(inventory:, event_key: "#{event_key}:user:#{user.id}", user:)
    end
  end

  private
    def stock_source_matches
      if kind == "stock_low"
        errors.add(:product_inventory, :invalid) unless product_inventory && stock_recipient_at_creation?
      elsif kind == "billing_incident"
        unless billing_incident && shop_id == billing_incident.shop_id && billing_incident.readable_by?(user) &&
            product_inventory_id.nil? && email_status == "not_applicable"
          errors.add(:base, :invalid)
        end
      elsif product_inventory_id.present? || (kind != "password_changed" && email_status != "not_applicable")
        errors.add(:base, :invalid)
      end
    end

    # Later deliveries re-check the right in StockLowNotificationJob; a revoked collaborator must not make
    # the suppression update invalid.
    def stock_recipient_at_creation?
      shop = product_inventory.shop
      return true if shop.user_id == user_id
      return true if persisted?

      user.present? && ShopAccess.staff_allows?(user:, shop:, permission: :stock)
    end

    def only_delivery_changes
      allowed = %w[email_status email_attempts email_attempted_at last_error_code updated_at]
      throw :abort unless (changes_to_save.keys - allowed).empty?
    end

    def record_personal_notification
      PersonalNotification.record!(user:, kind: notification_kind, source_key: "service_notification_event:#{id}")
    end

    def enqueue_email
      if kind == "stock_low"
        StockLowNotificationJob.perform_later(product_inventory.shop_id, product_inventory_id, id)
      elsif kind == "password_changed"
        ServiceNotificationEmailJob.perform_later(id)
      end
    end
end

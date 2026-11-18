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
#  product_inventory_id :bigint
#  user_id              :bigint           not null
#
# Indexes
#
#  index_service_notification_events_on_email_status_and_id   (email_status,id)
#  index_service_notification_events_on_event_key             (event_key) UNIQUE
#  index_service_notification_events_on_product_inventory_id  (product_inventory_id)
#  index_service_notification_events_on_user_id               (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (product_inventory_id => product_inventories.id) ON DELETE => cascade
#  fk_rails_...  (user_id => users.id) ON DELETE => cascade
#
class ServiceNotificationEvent < ApplicationRecord
  KINDS = %w[email_verification_requested email_change_requested secondary_email_requested password_reset_requested password_changed stock_low].freeze
  ACCOUNT_PURPOSES = {
    "email_verification" => "email_verification_requested",
    "email_change" => "email_change_requested",
    "secondary_email" => "secondary_email_requested",
    "password_reset" => "password_reset_requested"
  }.freeze

  belongs_to :user
  belongs_to :product_inventory, optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :event_key, presence: true, length: { maximum: 160 }
  validates :email_status, inclusion: { in: %w[not_applicable pending sending sent failed suppressed unknown] }
  validate :stock_source_matches
  before_update :only_delivery_changes
  after_create :record_personal_notification
  after_create_commit :enqueue_email

  def notification_kind
    return "stock" if kind == "stock_low"
    return "security" if kind.start_with?("password")

    "account"
  end

  def self.record_account!(user:, kind:, event_key:)
    raise ArgumentError unless (KINDS - [ "stock_low" ]).include?(kind.to_s)

    event = create_or_find_by!(event_key:) do |event|
      event.assign_attributes(user:, kind:, email_status: kind.to_s == "password_changed" ? "pending" : "not_applicable")
    end
    raise ArgumentError unless event.user_id == user.id && event.kind == kind.to_s

    event
  end

  def self.record_stock!(inventory:, event_key:)
    event = create_or_find_by!(event_key:) do |event|
      event.assign_attributes(user: inventory.shop.user, product_inventory: inventory, kind: "stock_low", email_status: "pending")
    end
    raise ArgumentError unless event.product_inventory_id == inventory.id && event.user_id == inventory.shop.user_id

    event
  end

  private
    def stock_source_matches
      if kind == "stock_low"
        errors.add(:product_inventory, :invalid) unless product_inventory && product_inventory.shop.user_id == user_id
      elsif product_inventory_id.present? || (kind != "password_changed" && email_status != "not_applicable")
        errors.add(:base, :invalid)
      end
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

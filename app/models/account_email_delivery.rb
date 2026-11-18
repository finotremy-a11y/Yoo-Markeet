# == Schema Information
#
# Table name: account_email_deliveries
#
#  id         :bigint           not null, primary key
#  purpose    :string           not null
#  created_at :datetime         not null
#  user_id    :bigint           not null
#
# Indexes
#
#  index_account_email_deliveries_for_rate_limit  (user_id,purpose,created_at)
#  index_account_email_deliveries_on_user_id      (user_id)
#
# Foreign Keys
#
#  fk_rails_...  (user_id => users.id)
#
class AccountEmailDelivery < ApplicationRecord
  PURPOSES = %w[email_verification email_change password_reset secondary_email].freeze

  belongs_to :user

  validates :purpose, inclusion: { in: PURPOSES }
  after_create :record_personal_notification

  def self.reserve!(user:, purpose:, at: Time.current)
    return false unless PURPOSES.include?(purpose)

    reserved = false
    user.with_lock do
      deliveries = where(user:, purpose:)
      deliveries.where("created_at <= ?", at - 24.hours).delete_all
      recent = deliveries.where(created_at: (at - 24.hours)..at)
      unless recent.where("created_at > ?", at - 1.minute).exists? || recent.count >= 5
        create!(user:, purpose:, created_at: at)
        reserved = true
      end
    end
    reserved
  end

  private
    def record_personal_notification
      ServiceNotificationEvent.record_account!(user:, kind: ServiceNotificationEvent::ACCOUNT_PURPOSES.fetch(purpose),
        event_key: "account_email_delivery:#{id}")
    end
end

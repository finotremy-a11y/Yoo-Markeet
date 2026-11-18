class NotificationPreference < ApplicationRecord
  CHANNELS_BY_CATEGORY = {
    "direct_messages" => %w[email].freeze,
    "group_announcements" => %w[app email].freeze,
    "shop_news" => %w[app email].freeze,
    "promotions" => %w[app email].freeze,
    "urgent_delivery_sms" => %w[sms].freeze
  }.freeze

  belongs_to :user
  has_many :notification_preference_events, dependent: :restrict_with_error

  validates :category, inclusion: { in: CHANNELS_BY_CATEGORY.keys }
  validates :channel, inclusion: { in: %w[app email sms] }
  validates :enabled, inclusion: { in: [ true, false ] }
  validates :revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :category, uniqueness: { scope: [ :user_id, :channel ] }
  validate :category_channel_pair

  private
    def category_channel_pair
      errors.add(:channel, :invalid) unless CHANNELS_BY_CATEGORY.fetch(category, []).include?(channel)
    end
end

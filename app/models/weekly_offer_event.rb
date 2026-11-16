class WeeklyOfferEvent < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :weekly_offer
  belongs_to :actor, class_name: "User"

  validates :action, :occurred_at, :session_id, :idempotency_key, presence: true
  validates :idempotency_key, length: { maximum: 255 }, uniqueness: { scope: :weekly_offer_id }
  validate :valid_event_data
  validate :same_shop
  before_update :prevent_changes
  before_destroy :prevent_changes

  private
    def valid_event_data
      errors.add(:event_data, :invalid) unless event_data.is_a?(Hash)
    end

    def same_shop
      errors.add(:weekly_offer, :invalid) unless weekly_offer&.shop_id == shop_id
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

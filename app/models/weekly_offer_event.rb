# == Schema Information
#
# Table name: weekly_offer_events
#
#  id              :bigint           not null, primary key
#  action          :string           not null
#  event_data      :jsonb            not null
#  idempotency_key :string           not null
#  occurred_at     :datetime         not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  actor_id        :bigint           not null
#  session_id      :bigint           not null
#  shop_id         :bigint           not null
#  weekly_offer_id :bigint           not null
#
# Indexes
#
#  index_weekly_offer_events_on_actor_id        (actor_id)
#  index_weekly_offer_events_on_id_and_shop_id  (id,shop_id) UNIQUE
#  index_weekly_offer_events_on_offer_key       (weekly_offer_id,idempotency_key) UNIQUE
#  index_weekly_offer_events_on_offer_time_id   (weekly_offer_id,occurred_at,id)
#  index_weekly_offer_events_on_session_id      (session_id)
#  index_weekly_offer_events_on_shop_id         (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([weekly_offer_id, shop_id] => weekly_offers[id, shop_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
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

# == Schema Information
#
# Table name: communication_delivery_pauses
#
#  id               :bigint           not null, primary key
#  paused_at        :datetime         not null
#  reason           :string           not null
#  resumed_at       :datetime
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  communication_id :bigint           not null
#  paused_by_id     :bigint
#  resumed_by_id    :bigint
#  shop_id          :bigint           not null
#
# Indexes
#
#  index_communication_delivery_pauses_on_communication_id  (communication_id)
#  index_communication_delivery_pauses_on_paused_by_id      (paused_by_id)
#  index_communication_delivery_pauses_on_resumed_by_id     (resumed_by_id)
#  index_communication_delivery_pauses_on_shop_id           (shop_id)
#  index_communication_delivery_pauses_open                 (communication_id) UNIQUE WHERE (resumed_at IS NULL)
#
# Foreign Keys
#
#  fk_communication_delivery_pause_shop  ([communication_id, shop_id] => communications[id, shop_id])
#  fk_rails_...                          (communication_id => communications.id)
#  fk_rails_...                          (paused_by_id => users.id)
#  fk_rails_...                          (resumed_by_id => users.id)
#  fk_rails_...                          (shop_id => shops.id)
#
class CommunicationDeliveryPause < ApplicationRecord
  REASONS = %w[permission_withdrawn account_suspended account_closed access_unavailable].freeze

  acts_as_tenant :shop

  belongs_to :communication
  belongs_to :paused_by, class_name: "User", optional: true
  belongs_to :resumed_by, class_name: "User", optional: true

  scope :open, -> { where(resumed_at: nil) }

  validates :reason, inclusion: { in: REASONS }
  validates :paused_at, presence: true
  validate :communication_belongs_to_shop
  before_update :preserve_history
  before_destroy :prevent_destruction

  private
    def communication_belongs_to_shop
      errors.add(:communication, :invalid) unless communication&.shop_id == shop_id && communication.confirmed?
    end

    def preserve_history
      if resumed_at_in_database.nil? && resumed_at.present? && resumed_by_id.present? &&
          (changes_to_save.keys - %w[resumed_at resumed_by_id updated_at]).empty?
        return
      end

      prevent_destruction
    end

    def prevent_destruction
      errors.add(:base, :invalid)
      throw :abort
    end
end

# == Schema Information
#
# Table name: communication_recipients
#
#  id                            :bigint           not null, primary key
#  attempts                      :integer          default(0), not null
#  channel                       :string           not null
#  confirmed_preference_revision :integer          default(0), not null
#  confirmed_revision            :integer          not null
#  delivered_at                  :datetime
#  last_error_code               :string(120)
#  status                        :string           default("pending"), not null
#  suppression_reason            :string(80)
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  communication_id              :bigint           not null
#  shop_id                       :bigint
#  user_id                       :bigint           not null
#
# Indexes
#
#  idx_on_user_id_created_at_id_f21eeaa515                       (user_id,created_at,id)
#  index_communication_recipients_for_dispatch                   (status,id)
#  index_communication_recipients_on_communication_id            (communication_id)
#  index_communication_recipients_on_communication_user_channel  (communication_id,user_id,channel) UNIQUE
#  index_communication_recipients_on_id_and_shop_id              (id,shop_id) UNIQUE
#  index_communication_recipients_on_shop_id                     (shop_id)
#  index_communication_recipients_on_user_id                     (user_id)
#
# Foreign Keys
#
#  fk_rails_...  ([communication_id, shop_id] => communications[id, shop_id])
#  fk_rails_...  (communication_id => communications.id)
#  fk_rails_...  (user_id => users.id)
#
class CommunicationRecipient < ApplicationRecord
  belongs_to :communication
  belongs_to :user
  has_many :communication_recipient_groups, dependent: :restrict_with_error
  has_many :groups, through: :communication_recipient_groups

  STATUSES = %w[pending sending sent failed suppressed unknown].freeze
  CHANNELS = %w[app email].freeze

  validates :channel, inclusion: { in: CHANNELS }
  validates :status, inclusion: { in: STATUSES }
  validates :confirmed_revision, numericality: { only_integer: true, greater_than: 0 }
  validates :confirmed_preference_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validates :attempts, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :identity_matches_confirmation
  before_update :limit_delivery_changes
  before_destroy :prevent_changes

  def pending?
    status == "pending"
  end

  private
    def identity_matches_confirmation
      errors.add(:communication, :invalid) unless communication&.confirmed? &&
        confirmed_revision == communication.confirmed_revision
      errors.add(:suppression_reason, :invalid) if (status == "suppressed") != suppression_reason.present?
      errors.add(:delivered_at, :invalid) if (status == "sent") != delivered_at.present?
    end

    def limit_delivery_changes
      allowed = %w[status suppression_reason attempts last_error_code delivered_at updated_at]
      return if (changes_to_save.keys - allowed).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

# == Schema Information
#
# Table name: conversations
#
#  id            :bigint           not null, primary key
#  closed_at     :datetime
#  revision      :integer          default(0), not null
#  scope_kind    :string           not null
#  status        :string           default("open"), not null
#  subject       :string           not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  created_by_id :bigint           not null
#  group_id      :bigint
#  order_id      :bigint
#  shop_id       :bigint
#
# Indexes
#
#  conversations_single_group_thread                     (group_id) UNIQUE WHERE (group_id IS NOT NULL)
#  index_conversations_on_created_by_id                  (created_by_id)
#  index_conversations_on_group_id                       (group_id)
#  index_conversations_on_order_id                       (order_id)
#  index_conversations_on_shop_id                        (shop_id)
#  index_conversations_on_shop_id_and_created_at_and_id  (shop_id,created_at,id)
#
# Foreign Keys
#
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...  (created_by_id => users.id)
#  fk_rails_...  (group_id => groups.id)
#  fk_rails_...  (order_id => orders.id)
#  fk_rails_...  (shop_id => shops.id)
#
class Conversation < ApplicationRecord
  belongs_to :shop, optional: true
  belongs_to :group, optional: true
  belongs_to :order, optional: true
  belongs_to :created_by, class_name: "User"
  has_many :conversation_participants, dependent: :destroy
  has_many :messages, dependent: :restrict_with_error

  validates :scope_kind, inclusion: { in: %w[direct shop group support] }
  validates :status, inclusion: { in: %w[open closed] }
  validates :subject, presence: true, length: { maximum: ->(_) { CommunicationLimits.subject_length } }
  validate :context_matches
  before_update :prevent_context_changes

  private
    def context_matches
      valid = case scope_kind
      when "direct", "support" then shop_id.nil? && group_id.nil? && order_id.nil?
      when "group" then shop_id.present? && group&.shop_id == shop_id && order_id.nil?
      when "shop" then shop_id.present? && group_id.nil? && (order.nil? || order.shop_id == shop_id)
      end
      errors.add(:base, :invalid) unless valid
    end

    def prevent_context_changes
      return if (changes_to_save.keys & %w[scope_kind shop_id group_id order_id created_by_id]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end

# == Schema Information
#
# Table name: messages
#
#  id                     :bigint           not null, primary key
#  body                   :text             not null
#  idempotency_key        :string           not null
#  published_at           :datetime
#  shop_sender_first_name :string(80)
#  status                 :string           default("published"), not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  author_id              :bigint           not null
#  conversation_id        :bigint           not null
#  order_id               :bigint
#  weekly_offer_id        :bigint
#
# Indexes
#
#  index_messages_on_author_id                                (author_id)
#  index_messages_on_author_id_and_created_at                 (author_id,created_at)
#  index_messages_on_conversation_and_weekly_offer            (conversation_id,weekly_offer_id) UNIQUE WHERE (weekly_offer_id IS NOT NULL)
#  index_messages_on_conversation_id                          (conversation_id)
#  index_messages_on_conversation_id_and_published_at_and_id  (conversation_id,published_at,id)
#  index_messages_on_order_id                                 (order_id)
#  index_messages_on_weekly_offer_id                          (weekly_offer_id)
#  messages_idempotency                                       (conversation_id,author_id,idempotency_key) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (author_id => users.id)
#  fk_rails_...  (conversation_id => conversations.id)
#  fk_rails_...  (order_id => orders.id)
#  fk_rails_...  (weekly_offer_id => weekly_offers.id)
#
class Message < ApplicationRecord
  belongs_to :conversation
  belongs_to :author, class_name: "User"
  belongs_to :order, optional: true
  belongs_to :weekly_offer, optional: true
  has_many :message_attachments, dependent: :destroy

  validates :body, presence: true, length: { maximum: ->(_) { CommunicationLimits.message_length } }
  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :shop_sender_first_name, length: { maximum: 80 }, allow_nil: true
  validates :status, inclusion: { in: %w[pending_scan attachment_failed awaiting_text_confirmation published hidden] }
  validate :order_matches_conversation
  validate :weekly_offer_matches_group, on: :create
  before_update :prevent_content_changes
  after_commit :broadcast_conversation_refresh

  private
    def broadcast_conversation_refresh
      if Rails.configuration.x.shop_conversation_cable_enabled
        if Conversation.where(id: conversation_id, scope_kind: "shop").exists?
          ShopConversationChannel.broadcast_to(conversation_id, { type: "refresh" })
        else
          PersonalConversationChannel.broadcast_message(self)
        end
      end
      AdminSupportConversationChannel.broadcast_message(self) if AdminSupportRealtimeGrant.enabled?
    rescue StandardError => error
      Rails.error.report(StandardError.new("Conversation broadcast failed"), handled: true, severity: :error,
        source: "conversation.broadcast", context: { error_class: error.class.name })
    end

    def order_matches_conversation
      errors.add(:order, :invalid) unless order_id == conversation&.order_id
    end

    def weekly_offer_matches_group
      return if weekly_offer.nil?

      conversation = self.conversation
      valid = conversation&.scope_kind == "group" && weekly_offer.published? &&
        weekly_offer.shop_id == conversation.shop_id &&
        ActsAsTenant.with_tenant(conversation.shop) do
          weekly_offer.weekly_offer_targets.exists?(group_id: conversation.group_id)
        end
      errors.add(:weekly_offer, :invalid) unless valid
    end

    def prevent_content_changes
      return if (changes_to_save.keys & %w[body author_id conversation_id order_id weekly_offer_id idempotency_key shop_sender_first_name]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end

class Message < ApplicationRecord
  belongs_to :conversation
  belongs_to :author, class_name: "User"
  belongs_to :order, optional: true
  belongs_to :weekly_offer, optional: true
  has_many :message_attachments, dependent: :destroy

  validates :body, presence: true, length: { maximum: ->(_) { CommunicationLimits.message_length } }
  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :status, inclusion: { in: %w[pending_scan attachment_failed awaiting_text_confirmation published hidden] }
  validate :order_matches_conversation
  validate :weekly_offer_matches_group, on: :create
  before_update :prevent_content_changes

  private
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
      return if (changes_to_save.keys & %w[body author_id conversation_id order_id weekly_offer_id idempotency_key]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end

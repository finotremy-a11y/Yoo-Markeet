class MessageReport < ApplicationRecord
  belongs_to :message
  belongs_to :reported_by, class_name: "User"
  has_many :communication_moderation_events, dependent: :restrict_with_error

  validates :reason, presence: true, length: { maximum: 500 }
  validates :status, inclusion: { in: %w[open dismissed actioned] }
  before_update :prevent_context_changes

  def shop
    message.conversation.shop
  end

  def shop_id
    message.conversation.shop_id
  end

  private
    def prevent_context_changes
      return if (changes_to_save.keys & %w[message_id shop_id reported_by_id reason]).empty?

      errors.add(:base, :invalid)
      throw :abort
    end
end

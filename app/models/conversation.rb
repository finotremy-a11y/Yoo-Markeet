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

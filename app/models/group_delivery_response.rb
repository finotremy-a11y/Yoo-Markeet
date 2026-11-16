class GroupDeliveryResponse < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :group_delivery
  belongs_to :group_delivery_proposal
  belongs_to :order
  belongs_to :buyer, class_name: "User", optional: true

  validates :decision, inclusion: { in: %w[pending accepted denied] }
  validate :context_matches
  before_update :workflow_only
  before_destroy :prevent_changes

  private
    def answer!(value)
      @answering = true
      update!(decision: value, responded_at: Time.current)
    ensure
      @answering = false
    end

    def context_matches
      unless order&.shop_id == shop_id && order&.group_delivery_id == group_delivery_id && order&.user_id == buyer_id
        errors.add(:order, :invalid)
      end
      unless group_delivery_proposal&.shop_id == shop_id && group_delivery_proposal&.group_delivery_id == group_delivery_id
        errors.add(:group_delivery_proposal, :invalid)
      end
    end

    def workflow_only
      prevent_changes unless @answering && decision_in_database == "pending" &&
        (changes_to_save.keys - %w[decision responded_at updated_at]).empty?
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

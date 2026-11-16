class GroupDeliveryProposal < ApplicationRecord
  acts_as_tenant :shop
  belongs_to :group_delivery
  belongs_to :source_version, class_name: "GroupDeliveryVersion"
  belongs_to :target_slot, class_name: "FulfillmentSlot"
  belongs_to :proposed_by, class_name: "User", optional: true
  belongs_to :place_choice_event, class_name: "GroupEvent", optional: true
  has_many :group_delivery_responses, dependent: :restrict_with_error

  validates :status, inclusion: { in: %w[pending applied denied withdrawn voided] }
  validates :reason, presence: true, length: { maximum: 2000 }, on: :create
  validates :idempotency_key, presence: true, length: { maximum: 128 }
  validates :proposed_fulfillment, :final_fulfillment_at, presence: true
  validate :context_matches
  before_update :workflow_only
  before_destroy :prevent_changes

  private
    def resolve!(decision)
      @resolving = true
      update!(status: decision, resolved_at: Time.current)
    ensure
      @resolving = false
    end

    def context_matches
      errors.add(:group_delivery, :invalid) unless group_delivery&.shop_id == shop_id
      unless source_version&.shop_id == shop_id && source_version&.group_delivery_id == group_delivery_id
        errors.add(:source_version, :invalid)
      end
      errors.add(:target_slot, :invalid) unless target_slot&.shop_id == shop_id
      if place_choice_event && (place_choice_event.shop_id != shop_id || place_choice_event.group_id != group_delivery&.group_id)
        errors.add(:place_choice_event, :invalid)
      end
    end

    def workflow_only
      prevent_changes unless @resolving && status_in_database == "pending" &&
        (changes_to_save.keys - %w[status resolved_at updated_at]).empty?
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

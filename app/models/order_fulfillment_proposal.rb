class OrderFulfillmentProposal < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :source_slot, class_name: "FulfillmentSlot", optional: true
  belongs_to :target_slot, class_name: "FulfillmentSlot", optional: true

  validates :status, inclusion: { in: %w[pending accepted denied withdrawn voided] }
  validates :reason, presence: true, length: { maximum: 2000 }, unless: -> { order&.anonymized_at? }
  validates :original_fulfillment, :proposed_fulfillment, :final_fulfillment_at, presence: true
  validates :source_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :identities_match
  before_update :only_allow_resolution
  before_destroy :prevent_changes

  private
    def resolve!(status)
      raise OrderWorkflow::InvalidTransition unless self.status == "pending"

      @resolving = true
      update!(status: status, resolved_at: Time.current)
    ensure
      @resolving = false
    end

    def identities_match
      errors.add(:order, :invalid) unless order && order.shop_id == shop_id
      return if order&.anonymized_at?

      %i[source_slot target_slot].each do |attribute|
        errors.add(attribute, :invalid) unless public_send(attribute)&.shop_id == shop_id
      end
    end

    def only_allow_resolution
      return if @resolving && (changes_to_save.keys - %w[status resolved_at updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

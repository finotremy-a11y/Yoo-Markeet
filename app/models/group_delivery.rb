class GroupDelivery < ApplicationRecord
  include AASM
  acts_as_tenant :shop

  belongs_to :group
  belongs_to :weekly_offer
  belongs_to :current_version, class_name: "GroupDeliveryVersion", optional: true
  has_many :group_delivery_versions, dependent: :restrict_with_error
  has_many :group_delivery_proposals, dependent: :restrict_with_error
  has_many :orders, dependent: :restrict_with_error

  validates :cohort_revision, numericality: { only_integer: true, greater_than_or_equal_to: 0 }
  validate :context_matches
  before_update :workflow_only
  before_destroy :prevent_changes

  aasm column: :status do
    state :draft, initial: true
    state :confirmed
    state :closed
  end

  private
    def apply_version!(version)
      @workflow = true
      update!(current_version: version, status: "confirmed")
    ensure
      @workflow = false
    end

    def advance_cohort!
      @workflow = true
      update!(cohort_revision: cohort_revision + 1)
    ensure
      @workflow = false
    end

    def context_matches
      errors.add(:group, :invalid) unless group&.shop_id == shop_id
      errors.add(:weekly_offer, :invalid) unless weekly_offer&.shop_id == shop_id &&
        WeeklyOfferTarget.exists?(shop_id: shop_id, weekly_offer_id: weekly_offer_id, group_id: group_id)
      if current_version && (current_version.shop_id != shop_id || current_version.group_delivery_id != id)
        errors.add(:current_version, :invalid)
      end
    end

    def workflow_only
      prevent_changes unless @workflow && (changes_to_save.keys - %w[current_version_id status cohort_revision updated_at]).empty?
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

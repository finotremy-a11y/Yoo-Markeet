class OrderCancellationRequest < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :requested_by, class_name: "User"
  has_many :order_events, dependent: :restrict_with_error

  validates :status, inclusion: { in: %w[pending accepted denied closed_by_refusal] }
  validate :order_matches
  before_update :only_allow_workflow_resolution
  before_destroy :prevent_changes

  private
    def resolve!(status)
      @workflow_resolution = true
      update!(status: status)
    ensure
      @workflow_resolution = false
    end

    def order_matches
      errors.add(:order, :invalid) unless order && order.shop_id == shop_id && order.user_id == requested_by_id
    end

    def only_allow_workflow_resolution
      return if @workflow_resolution && status_in_database == "pending" && will_save_change_to_status? &&
        (changes_to_save.keys - %w[status updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

class OrderPriceProposal < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :order
  belongs_to :order_item

  validates :status, inclusion: { in: %w[pending accepted denied voided] }
  before_update :only_allow_resolution
  before_destroy :prevent_changes

  private
    def resolve!(status)
      @resolving = true
      update!(status: status)
    ensure
      @resolving = false
    end

    def only_allow_resolution
      return if @resolving && status_in_database == "pending" && will_save_change_to_status? &&
        (changes_to_save.keys - %w[status updated_at]).empty?

      prevent_changes
    end

    def prevent_changes
      errors.add(:base, :invalid)
      throw :abort
    end
end

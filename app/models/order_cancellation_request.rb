# == Schema Information
#
# Table name: order_cancellation_requests
#
#  id              :bigint           not null, primary key
#  status          :string           default("pending"), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  order_id        :bigint           not null
#  requested_by_id :bigint
#  shop_id         :bigint           not null
#
# Indexes
#
#  index_cancellation_requests_on_identity               (id,shop_id,order_id) UNIQUE
#  index_one_pending_cancellation_per_order              (order_id) UNIQUE WHERE ((status)::text = 'pending'::text)
#  index_order_cancellation_requests_on_order_id         (order_id)
#  index_order_cancellation_requests_on_requested_by_id  (requested_by_id)
#  index_order_cancellation_requests_on_shop_id          (shop_id)
#  index_pending_cancellations_for_reminders             (created_at,id) WHERE ((status)::text = 'pending'::text)
#
# Foreign Keys
#
#  fk_rails_...  ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...  (requested_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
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

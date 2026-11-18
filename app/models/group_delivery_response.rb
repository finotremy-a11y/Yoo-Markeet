# == Schema Information
#
# Table name: group_delivery_responses
#
#  id                          :bigint           not null, primary key
#  decision                    :string           default("pending"), not null
#  responded_at                :datetime
#  source_fulfillment_revision :integer          not null
#  created_at                  :datetime         not null
#  updated_at                  :datetime         not null
#  buyer_id                    :bigint
#  group_delivery_id           :bigint           not null
#  group_delivery_proposal_id  :bigint           not null
#  order_id                    :bigint
#  shop_id                     :bigint           not null
#
# Indexes
#
#  group_delivery_responses_one_order                   (group_delivery_proposal_id,order_id) UNIQUE
#  index_group_delivery_responses_on_buyer_id           (buyer_id)
#  index_group_delivery_responses_on_group_delivery_id  (group_delivery_id)
#  index_group_delivery_responses_on_order_id           (order_id)
#  index_group_delivery_responses_on_shop_id            (shop_id)
#
# Foreign Keys
#
#  fk_rails_...                      (buyer_id => users.id) ON DELETE => nullify
#  fk_rails_...                      (shop_id => shops.id)
#  group_delivery_response_order     ([order_id, shop_id, group_delivery_id] => orders[id, shop_id, group_delivery_id])
#  group_delivery_response_proposal  ([group_delivery_proposal_id, shop_id, group_delivery_id] => group_delivery_proposals[id, shop_id, group_delivery_id])
#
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

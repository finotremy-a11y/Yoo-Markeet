# == Schema Information
#
# Table name: order_price_proposals
#
#  id                   :bigint           not null, primary key
#  new_line_total_cents :bigint           not null
#  new_unit_price_cents :integer          not null
#  new_price_rule       :jsonb
#  old_line_total_cents :bigint           not null
#  old_price_rule       :jsonb            not null
#  old_unit_price_cents :integer          not null
#  status               :string           default("pending"), not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  order_id             :bigint           not null
#  order_item_id        :bigint           not null
#  shop_id              :bigint           not null
#
# Indexes
#
#  index_one_pending_price_proposal_per_order           (order_id) UNIQUE WHERE ((status)::text = 'pending'::text)
#  index_order_price_proposals_on_identity              (id,shop_id,order_id) UNIQUE
#  index_order_price_proposals_on_order_item_id         (order_item_id)
#  index_order_price_proposals_on_shop_id               (shop_id)
#  index_order_price_proposals_on_shop_id_and_order_id  (shop_id,order_id)
#
# Foreign Keys
#
#  fk_order_price_proposals_item_identity  ([order_item_id, shop_id, order_id] => order_items[id, shop_id, order_id])
#  fk_rails_...                            ([order_id, shop_id] => orders[id, shop_id])
#  fk_rails_...                            (shop_id => shops.id)
#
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

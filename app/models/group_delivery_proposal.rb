# == Schema Information
#
# Table name: group_delivery_proposals
#
#  id                     :bigint           not null, primary key
#  final_fulfillment_at   :datetime         not null
#  idempotency_key        :string           not null
#  proposed_fulfillment   :jsonb            not null
#  reason                 :text
#  resolved_at            :datetime
#  source_cohort_revision :integer          not null
#  status                 :string           default("pending"), not null
#  created_at             :datetime         not null
#  updated_at             :datetime         not null
#  group_delivery_id      :bigint           not null
#  place_choice_event_id  :bigint
#  proposed_by_id         :bigint
#  shop_id                :bigint           not null
#  source_version_id      :bigint           not null
#  target_slot_id         :bigint           not null
#
# Indexes
#
#  group_delivery_one_pending_proposal                      (group_delivery_id) UNIQUE WHERE ((status)::text = 'pending'::text)
#  group_delivery_proposals_identity                        (id,shop_id,group_delivery_id) UNIQUE
#  group_delivery_proposals_operation                       (group_delivery_id,idempotency_key) UNIQUE
#  index_group_delivery_proposals_on_place_choice_event_id  (place_choice_event_id)
#  index_group_delivery_proposals_on_proposed_by_id         (proposed_by_id)
#  index_group_delivery_proposals_on_shop_id                (shop_id)
#  index_group_delivery_proposals_on_source_version_id      (source_version_id)
#  index_group_delivery_proposals_on_target_slot_id         (target_slot_id)
#
# Foreign Keys
#
#  fk_rails_...                    ([group_delivery_id, shop_id] => group_deliveries[id, shop_id])
#  fk_rails_...                    ([target_slot_id, shop_id] => fulfillment_slots[id, shop_id])
#  fk_rails_...                    (place_choice_event_id => group_events.id)
#  fk_rails_...                    (proposed_by_id => users.id) ON DELETE => nullify
#  fk_rails_...                    (shop_id => shops.id)
#  group_delivery_proposal_source  ([source_version_id, shop_id, group_delivery_id] => group_delivery_versions[id, shop_id, group_delivery_id])
#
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

# == Schema Information
#
# Table name: group_deliveries
#
#  id                 :bigint           not null, primary key
#  cohort_revision    :integer          default(0), not null
#  status             :string           default("draft"), not null
#  created_at         :datetime         not null
#  updated_at         :datetime         not null
#  current_version_id :bigint
#  group_id           :bigint           not null
#  shop_id            :bigint           not null
#  weekly_offer_id    :bigint           not null
#
# Indexes
#
#  group_deliveries_context_identity                          (id,shop_id,group_id,weekly_offer_id) UNIQUE
#  idx_on_weekly_offer_id_group_id_shop_id_e467e3fb06         (weekly_offer_id,group_id,shop_id)
#  index_group_deliveries_on_current_version_id               (current_version_id)
#  index_group_deliveries_on_id_and_shop_id                   (id,shop_id) UNIQUE
#  index_group_deliveries_on_shop_id_and_group_id_and_status  (shop_id,group_id,status)
#
# Foreign Keys
#
#  fk_rails_...                      ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...                      ([weekly_offer_id, group_id, shop_id] => weekly_offer_targets[weekly_offer_id, group_id, shop_id])
#  fk_rails_...                      (shop_id => shops.id)
#  group_deliveries_current_version  ([current_version_id, shop_id, id] => group_delivery_versions[id, shop_id, group_delivery_id])
#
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

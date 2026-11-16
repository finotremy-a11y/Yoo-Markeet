# == Schema Information
#
# Table name: group_requests
#
#  id                  :bigint           not null, primary key
#  decided_at          :datetime
#  decision_reason     :string
#  group_name          :string           not null
#  representative_name :string           not null
#  representative_role :string           not null
#  status              :string           default("pending"), not null
#  created_at          :datetime         not null
#  updated_at          :datetime         not null
#  decided_by_id       :bigint
#  group_id            :bigint
#  requested_by_id     :bigint           not null
#  shop_id             :bigint           not null
#
# Indexes
#
#  index_group_requests_on_decided_by_id                      (decided_by_id)
#  index_group_requests_on_group_id_and_shop_id               (group_id,shop_id)
#  index_group_requests_on_id_and_shop_id                     (id,shop_id) UNIQUE
#  index_group_requests_on_requested_by_id                    (requested_by_id)
#  index_group_requests_on_shop_id_and_status_and_created_at  (shop_id,status,created_at)
#
# Foreign Keys
#
#  fk_rails_...  ([group_id, shop_id] => groups[id, shop_id])
#  fk_rails_...  (decided_by_id => users.id)
#  fk_rails_...  (requested_by_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class GroupRequest < ApplicationRecord
  acts_as_tenant :shop

  belongs_to :requested_by, class_name: "User"
  belongs_to :decided_by, class_name: "User", optional: true
  belongs_to :group, optional: true

  validates :representative_name, :representative_role, :group_name, presence: true
  validates :representative_name, :representative_role, length: { maximum: 200 }
  validates :group_name, length: { maximum: 200 }
  validates :status, inclusion: { in: %w[pending accepted refused] }
  validates :decision_reason, length: { maximum: 500 }
  validate :decision_fields_match_status
  before_update :only_allow_decision

  private
    def decision_fields_match_status
      pending = status == "pending"
      errors.add(:decided_at, :invalid) if pending != decided_at.nil?
      errors.add(:decided_by, :invalid) if pending != decided_by_id.nil?
      errors.add(:group, :invalid) if status == "accepted" && (group.nil? || group.shop_id != shop_id)
      errors.add(:group, :invalid) if status != "accepted" && group.present?
    end

    def only_allow_decision
      allowed = %w[status decided_by_id decided_at decision_reason group_id updated_at]
      return if status_in_pending_transition? && (changes_to_save.keys - allowed).empty?

      errors.add(:base, :invalid)
      throw :abort
    end

    def status_in_pending_transition?
      status_in_database == "pending" && status.in?(%w[accepted refused]) &&
        changes_to_save[:decided_at].present? && changes_to_save[:decided_by_id].present?
    end
end

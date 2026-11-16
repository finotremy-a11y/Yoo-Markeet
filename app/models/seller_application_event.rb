# == Schema Information
#
# Table name: seller_application_events
#
#  id                            :bigint           not null, primary key
#  event_type                    :string           not null
#  from_status                   :string
#  occurred_at                   :datetime         not null
#  reason                        :text
#  to_status                     :string
#  created_at                    :datetime         not null
#  updated_at                    :datetime         not null
#  actor_id                      :bigint
#  seller_application_id         :bigint           not null
#  seller_application_version_id :bigint
#
# Indexes
#
#  idx_on_seller_application_version_id_e5cf5c8990           (seller_application_version_id)
#  index_seller_application_events_on_actor_id               (actor_id)
#  index_seller_application_events_on_application_and_time   (seller_application_id,occurred_at)
#  index_seller_application_events_on_seller_application_id  (seller_application_id)
#
# Foreign Keys
#
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (seller_application_id => seller_applications.id)
#  fk_rails_...  (seller_application_version_id => seller_application_versions.id)
#
class SellerApplicationEvent < ApplicationRecord
  belongs_to :seller_application
  belongs_to :seller_application_version, optional: true
  belongs_to :actor, class_name: "User", optional: true

  validates :event_type, :occurred_at, presence: true
  validates :event_type, inclusion: { in: %w[draft_created application_updated document_uploaded document_removed submitted revision_submitted information_requested accepted rejected document_scan_rejected shop_closed] }
  validates :reason, presence: true, if: -> { %w[information_requested rejected].include?(event_type) }
end

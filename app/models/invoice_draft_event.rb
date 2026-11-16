# == Schema Information
#
# Table name: invoice_draft_events
#
#  id                       :bigint           not null, primary key
#  action                   :string           not null
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  actor_id                 :bigint
#  invoice_draft_id         :bigint           not null
#  invoice_draft_version_id :bigint
#  shop_id                  :bigint           not null
#
# Indexes
#
#  index_invoice_draft_events_on_actor_id                  (actor_id)
#  index_invoice_draft_events_on_invoice_draft_id_and_id   (invoice_draft_id,id)
#  index_invoice_draft_events_on_invoice_draft_version_id  (invoice_draft_version_id)
#  index_invoice_draft_events_on_shop_id                   (shop_id)
#
# Foreign Keys
#
#  fk_rails_...  ([invoice_draft_id, shop_id] => invoice_drafts[id, shop_id])
#  fk_rails_...  ([invoice_draft_version_id, shop_id, invoice_draft_id] => invoice_draft_versions[id, shop_id, invoice_draft_id])
#  fk_rails_...  (actor_id => users.id)
#  fk_rails_...  (shop_id => shops.id)
#
class InvoiceDraftEvent < ApplicationRecord
  include ImmutableDocument
  belongs_to :actor, class_name: "User", optional: true
  belongs_to :invoice_draft_version, optional: true
  validates :action, inclusion: { in: %w[prepare generate abandon] }
end

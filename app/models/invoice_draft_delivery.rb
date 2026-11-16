# == Schema Information
#
# Table name: invoice_draft_deliveries
#
#  id               :bigint           not null, primary key
#  released_at      :datetime
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  delivery_note_id :bigint           not null
#  invoice_draft_id :bigint           not null
#  shop_id          :bigint           not null
#
# Indexes
#
#  index_invoice_draft_deliveries_on_invoice_draft_id  (invoice_draft_id)
#  index_invoice_draft_deliveries_on_shop_id           (shop_id)
#  index_invoice_selection_identity                    (invoice_draft_id,delivery_note_id) UNIQUE
#  index_one_active_invoice_selection_per_note         (delivery_note_id) UNIQUE WHERE (released_at IS NULL)
#
# Foreign Keys
#
#  fk_rails_...  ([delivery_note_id, shop_id] => delivery_notes[id, shop_id])
#  fk_rails_...  ([invoice_draft_id, shop_id] => invoice_drafts[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class InvoiceDraftDelivery < ApplicationRecord
  include ImmutableDocument
  belongs_to :delivery_note
end

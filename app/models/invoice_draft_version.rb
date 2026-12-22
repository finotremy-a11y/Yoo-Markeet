# == Schema Information
#
# Table name: invoice_draft_versions
#
#  id               :bigint           not null, primary key
#  generation_key   :string           not null
#  number           :integer          not null
#  redacted_at      :datetime
#  snapshot         :jsonb            not null
#  created_at       :datetime         not null
#  updated_at       :datetime         not null
#  invoice_draft_id :bigint           not null
#  shop_id          :bigint           not null
#
# Indexes
#
#  index_invoice_draft_versions_on_invoice_draft_id_and_number  (invoice_draft_id,number) UNIQUE
#  index_invoice_draft_versions_on_shop_id                      (shop_id)
#  index_invoice_versions_generation_key                        (invoice_draft_id,generation_key) UNIQUE
#  index_invoice_versions_identity                              (id,shop_id,invoice_draft_id) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  ([invoice_draft_id, shop_id] => invoice_drafts[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#
class InvoiceDraftVersion < ApplicationRecord
  include ImmutableDocument
  validates :number, numericality: { only_integer: true, greater_than: 0 }
  validates :snapshot, :generation_key, presence: true

  def self.redact_source!(note:, at:, detached_source_ids: [])
    draft_ids = InvoiceDraftDelivery.where(shop_id: note.shop_id, delivery_note_id: note.id).select(:invoice_draft_id)
    where(shop_id: note.shop_id, invoice_draft_id: draft_ids).find_each do |version|
      snapshot = version.snapshot.deep_dup
      snapshot.fetch("deliveries").each do |delivery|
        next unless delivery.fetch("note_id") == note.id

        delivery["content"] = delivery.fetch("content").slice("items", "subtotal_cents", "fee_cents", "total_cents")
      end
      where(id: version.id, shop_id: note.shop_id).update_all(snapshot: snapshot, redacted_at: at)
      PlatformExportAuthorizationItem.detach_source!(
        source_type: "invoice_draft_version", source_id: version.id, shop_id: note.shop_id,
        at:, reason: "Invoice draft version source redacted"
      )
    end
    InvoiceDraft.where(shop_id: note.shop_id, id: draft_ids).find_each do |draft|
      next if draft.delivery_notes.where(anonymized_at: nil).where.not(id: detached_source_ids).exists?

      InvoiceDraft.where(id: draft.id, shop_id: note.shop_id).update_all(professional_customer_id: nil)
    end
  end
end

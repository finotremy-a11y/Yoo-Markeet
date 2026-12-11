class PlatformExportAuthorizationItem < ApplicationRecord
  acts_as_tenant :shop

  SOURCE_TYPES = %w[order delivery_note invoice_draft_version].freeze
  SOURCE_ID_COLUMNS = {
    "order" => :order_id,
    "delivery_note" => :delivery_note_id,
    "invoice_draft_version" => :invoice_draft_version_id
  }.freeze

  belongs_to :shop
  belongs_to :platform_export_authorization, inverse_of: :items
  belongs_to :order, optional: true
  belongs_to :delivery_note, optional: true
  belongs_to :invoice_draft_version, optional: true

  validates :source_type, :source_reference, :snapshot_digest, presence: true
  validates :source_type, inclusion: { in: SOURCE_TYPES }
  validates :snapshot_digest, format: { with: /\A[0-9a-f]{64}\z/ }
  validate :source_matches_type

  def self.detach_source!(source_type:, source_id:, shop_id:, at:, reason:)
    column = SOURCE_ID_COLUMNS.fetch(source_type) do
      raise ArgumentError, "Unsupported platform export source"
    end
    raise ArgumentError, "A source identity and reason are required" if source_id.blank? || shop_id.blank? || reason.to_s.strip.blank?

    where(shop_id:, source_shop_id: shop_id, source_type:, column => source_id).update_all(
      order_id: nil,
      delivery_note_id: nil,
      invoice_draft_id: nil,
      invoice_draft_version_id: nil,
      source_shop_id: nil,
      source_unavailable_at: at,
      source_unavailable_reason: reason.to_s.strip,
      updated_at: at
    )
  end

  private
    def source_matches_type
      return if persisted? && order_id.nil? && delivery_note_id.nil? &&
        invoice_draft_version_id.nil? && source_shop_id.nil?

      column = self.class::SOURCE_ID_COLUMNS[source_type]
      source_id = public_send(column) if column
      return if source_id.present? && source_shop_id == shop_id

      errors.add(:base, :invalid)
    end
end

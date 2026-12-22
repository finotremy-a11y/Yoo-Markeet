require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2bSyntheticIssuance < ApplicationRecord
  acts_as_tenant :shop

  FLAG = "BILLING_B2B_SYNTHETIC_RETENTION_TEST"

  class Unavailable < StandardError; end
  class Invalid < StandardError; end

  before_create :require_record_api!
  before_update :preserve_identity!
  before_destroy :prevent_destroy!

  def self.enabled?
    Rails.env.test? && ENV[FLAG] == "1" && BillingFeature.enabled?
  end

  def self.verify_access!
    raise Unavailable unless enabled?

    BillingIsolatedSchemaGuard.verify!
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    raise Unavailable, error.message
  end

  def self.retention_active!
    if enabled?
      verify_access!
      raise Unavailable, "Synthetic retention schema is unavailable" unless table_exists?

      true
    elsif Rails.env.test? && table_exists?
      raise Unavailable, "Synthetic retention schema requires its test opt-in"
    else
      false
    end
  end

  # The caller must hold the shop lock and create the document, link, and marker in the same transaction.
  def self.record!(document:, note:)
    verify_access!
    raise Invalid unless ActiveRecord::Base.connection.transaction_open? &&
      document.is_a?(BillingDocument) && document.persisted? &&
      note.is_a?(DeliveryNote) && note.persisted? &&
      document.shop_id == note.shop_id && ActsAsTenant.current_tenant&.id == note.shop_id

    Shop.lock.find(note.shop_id)
    order = Order.lock.find_by!(id: note.order_id, shop_id: note.shop_id)
    note = DeliveryNote.lock.find_by!(id: note.id, shop_id: note.shop_id, order_id: order.id)
    document = BillingDocument.find_by!(id: document.id, shop_id: note.shop_id, kind: "invoice")
    link = BillingDocumentDelivery.find_by(
      shop_id: note.shop_id, billing_document_id: document.id, delivery_note_id: note.id
    )
    raise Invalid unless link

    existing = find_by(shop_id: note.shop_id, delivery_note_id: note.id)
    if existing
      raise Invalid unless existing.billing_document_id == document.id && existing.marked_at?
      raise Invalid if note.anonymized_at?
      if existing.source_detached_at?
        raise Invalid if note.professional_customer_id.present?
      else
        raise Invalid if order.anonymized_at? || note.professional_customer_id.nil?
      end

      return existing
    end
    raise Invalid if order.anonymized_at? || note.anonymized_at? || note.professional_customer_id.nil?

    marker = new(shop_id: note.shop_id, billing_document_id: document.id, delivery_note_id: note.id, marked_at: Time.current)
    marker.send(:allow_record_api!)
    marker.save!
    marker
  end

  private
    def allow_record_api!
      @record_api = true
    end

    def require_record_api!
      raise Invalid unless @record_api
    end

    def preserve_identity!
      allowed = changes_to_save.keys - %w[source_detached_at updated_at]
      raise Invalid unless allowed.empty? && source_detached_at_was.nil? && source_detached_at.present?
    end

    def prevent_destroy!
      raise Invalid
    end
end

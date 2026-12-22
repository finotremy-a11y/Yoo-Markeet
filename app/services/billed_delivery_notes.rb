class BilledDeliveryNotes
  class SchemaUnavailable < StandardError; end

  def self.exclude(scope, shop_id:)
    unless BillingDocumentDelivery.table_exists?
      raise SchemaUnavailable, "Billing schema is unavailable" if BillingFeature.enabled?

      return scope
    end

    scope.where.not(id: BillingDocumentDelivery.where(shop_id: shop_id).select(:delivery_note_id))
  end
end

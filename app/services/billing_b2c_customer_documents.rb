class BillingB2cCustomerDocuments
  def self.available?(kind)
    case kind
    when :invoice then BillingB2cInvoiceWorkflow.available?
    when :credit then BillingB2cCreditWorkflow.available?
    else false
    end
  end

  def self.read!(actor:, order_id:, kind:, credit_id: nil)
    raise ActiveRecord::RecordNotFound unless available?(kind)
    raise Pundit::NotAuthorizedError unless actor.is_a?(User) && actor.id && Current.session&.user_id == actor.id
    raise ActiveRecord::RecordNotFound unless order_id.is_a?(Integer) && order_id.positive?
    if kind == :credit && !(credit_id.is_a?(Integer) && credit_id.positive?)
      raise ActiveRecord::RecordNotFound
    end
    raise Pundit::NotAuthorizedError if ActiveRecord::Base.connection.transaction_open?

    ActsAsTenant.without_tenant do
      order = OrderPolicy::Scope.new(actor, Order).resolve.select(:id, :shop_id, :user_id).find(order_id)
      ActsAsTenant.with_tenant(Shop.find(order.shop_id)) do
        Order.transaction do
          user, = OrderActorLock.call(actor:)
          order = OrderPolicy::Scope.new(user, Order).resolve.select(:id, :shop_id, :user_id)
            .lock("FOR SHARE").find(order_id)
          raise Pundit::NotAuthorizedError unless OrderPolicy.new(user, order).show?
          raise ActiveRecord::RecordNotFound unless available?(kind)

          if kind == :invoice
            invoice = BillingDocument.lock.find_by!(shop_id: order.shop_id, b2c_order_id: order.id, kind: "invoice")
            BillingB2cInvoiceWorkflow.send(:verify_archived_document!, document: invoice)
          else
            invoice = BillingDocument.lock.find_by!(shop_id: order.shop_id, b2c_order_id: order.id, kind: "invoice")
            invoice, fiscal = BillingB2cCreditWorkflow.send(:archived_invoice!,
              shop_id: order.shop_id, order_id: order.id, invoice_id: invoice.id)
            total = BillingDocument.where(shop_id: order.shop_id, original_invoice_id: invoice.id, kind: "credit")
              .sum(:amount_cents)
            raise BillingDocumentFileArchive::InvalidFile if total > invoice.amount_cents

            credit = BillingDocument.lock.find_by!(id: credit_id, shop_id: order.shop_id,
              original_invoice_id: invoice.id, kind: "credit")
            reason = credit.snapshot.is_a?(Hash) && credit.snapshot["reason"]
            raise BillingDocumentFileArchive::InvalidFile unless BillingB2cCreditWorkflow::REASONS.include?(reason)

            BillingB2cCreditWorkflow.send(:verify_credit!, credit:, invoice:, fiscal:, actor_id: nil,
              request_key: credit.request_key, reason:)
          end
        end
      end
    end
  end
end

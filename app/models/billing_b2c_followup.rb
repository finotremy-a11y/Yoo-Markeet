class BillingB2cFollowup < ApplicationRecord
  acts_as_tenant :shop

  default_scope -> {
    BillingB2cFollowupGuard.verify!
    raise Pundit::NotAuthorizedError unless ActsAsTenant.current_tenant

    where(shop_id: ActsAsTenant.current_tenant.id)
  }

  around_create :authorize_creation

  def readonly?
    persisted? || super
  end

  private
    def authorize_creation
      BillingB2cFollowupGuard.verify!
      actor_id = Current.session&.user_id
      BillingB2cHandoverAccess.with_order!(actor_id:, order_id:) do |user, order, items|
        event = BillingB2cHandoverEvent.active.find_by(id: handover_event_id, shop_id:, order_id:)
        unless shop_id == order.shop_id && event && event.actor_id == user.id &&
            BillingB2cFollowupWorkflow.complete_handover?(event, items)
          raise BillingB2cFollowupWorkflow::Invalid, "Follow-up requires the current complete handover"
        end
        yield
      end
    end
end

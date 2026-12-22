class BillingB2cFollowupEvaluation < ApplicationRecord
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
      BillingB2cHandoverAccess.with_order!(actor_id:, order_id:) do |user, order, _items|
        access = Current.shop_access
        unless shop_id == order.shop_id && access&.owner? && user.seller? &&
            BillingB2cFollowup.exists?(id: followup_id, shop_id:, order_id:) &&
            BillingB2cHandoverEvent.exists?(id: handover_event_id, shop_id:, order_id:)
          raise Pundit::NotAuthorizedError
        end
        BillingB2cFollowupWorkflow.validate_evaluation!(self, user:, order:)
        yield
      end
    end
end

class BillingB2bDeliveryProofEvent < ApplicationRecord
  acts_as_tenant :shop

  default_scope -> {
    BillingB2bDeliveryProofAccess.verify!
    raise Pundit::NotAuthorizedError unless ActsAsTenant.current_tenant

    where(shop_id: ActsAsTenant.current_tenant.id)
  }

  belongs_to :proof, class_name: "BillingB2bDeliveryProof"
  belongs_to :order
  belongs_to :delivery_note
  belongs_to :actor, class_name: "User"
  belongs_to :review_event, class_name: "BillingB2bDeliveryProofEvent", optional: true

  before_create -> { BillingB2bDeliveryProofWorkflow.assert_write_context!(self) }

  def readonly?
    persisted? || super
  end
end

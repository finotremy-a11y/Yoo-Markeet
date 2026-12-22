class BillingB2bDeliveryProof < ApplicationRecord
  acts_as_tenant :shop

  default_scope -> {
    BillingB2bDeliveryProofAccess.verify!
    raise Pundit::NotAuthorizedError unless ActsAsTenant.current_tenant

    where(shop_id: ActsAsTenant.current_tenant.id)
  }

  belongs_to :order
  belongs_to :delivery_note
  belongs_to :actor, class_name: "User"
  belongs_to :blob, class_name: "ActiveStorage::Blob"
  has_one_attached :document, service: :test

  validates :customer_name, presence: true, length: { maximum: 200 }
  before_create -> { BillingB2bDeliveryProofWorkflow.assert_write_context!(self) }

  def actual_at
    self[:actual_at]&.utc&.to_time
  end

  def readonly?
    persisted? || super
  end
end

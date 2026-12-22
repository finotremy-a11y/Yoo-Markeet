class BillingB2cHandoverEvent < ApplicationRecord
  acts_as_tenant :shop

  # Queries fail closed before tenant/business reads, even outside the Ruby API.
  default_scope -> {
    BillingB2cHandoverAccess.verify!
    raise Pundit::NotAuthorizedError unless ActsAsTenant.current_tenant

    where(shop_id: ActsAsTenant.current_tenant.id)
  }

  belongs_to :order, optional: true
  belongs_to :actor, class_name: "User", optional: true
  belongs_to :original_event, class_name: "BillingB2cHandoverEvent", optional: true

  # A correction or withdrawal supersedes its predecessor by its immutable FK.
  # Post-invoice declarations remain historical events, never active attestations.
  scope :active, -> {
    where(action: %w[record correct]).or(where(action: "amend", reason: "attestation_error"))
      .where.not(id: BillingB2cHandoverEvent.where.not(original_event_id: nil).select(:original_event_id))
  }

  before_validation -> { BillingB2cHandoverAccess.verify! }
  validate :order_belongs_to_shop
  around_create :authorize_and_validate_append

  # The equivalent scoped existence check avoids loading payment columns.
  def validate_tenant_association?(reflection)
    reflection.name == :order ? false : super
  end

  def active?
    self.class.active.exists?(id:, shop_id:, order_id:)
  end

  def readonly?
    persisted? || super
  end

  private
    def order_belongs_to_shop
      return if order_id.nil? || Order.where(id: order_id, shop_id: shop_id).exists?

      errors.add(:order, :invalid)
    end

    def authorize_and_validate_append
      BillingB2cHandoverAccess.with_order!(actor_id:, order_id:) do |_user, order, source_items|
        unless occurred_at.nil?
          raise BillingB2cHandover::Invalid, "Handover timestamps are assigned by the database"
        end
        BillingB2cHandover.validate_event!(self, order, source_items)
        yield
      end
    end
end

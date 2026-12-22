require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2cHandoverAccess
  def self.available?
    return false unless BillingFeature.enabled? && Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" &&
      ENV["BILLING_B2C_HANDOVER_TEST"] == "1"

    verify!
    true
  rescue BillingIsolatedSchemaGuard::Unavailable => error
    Rails.logger.warn("B2C handover test unavailable: #{error.class}")
    false
  end

  def self.verify!
    unless Rails.env.test? && ENV["BILLING_ISOLATED_TEST"] == "1" && ENV["BILLING_B2C_HANDOVER_TEST"] == "1"
      raise BillingIsolatedSchemaGuard::Unavailable, "B2C handover requires explicit isolated test opt-in"
    end
    BillingIsolatedSchemaGuard.verify!
  end

  def self.with_order!(actor_id:, order_id:)
    verify!
    tenant_id = ActsAsTenant.current_tenant&.id
    caller_session = Current.session
    unless tenant_id && actor_id && caller_session&.user_id == actor_id
      raise Pundit::NotAuthorizedError
    end
    snapshot = [ caller_session.id, caller_session.selected_shop_id, caller_session.shop_context_version ]

    ApplicationRecord.transaction(requires_new: true) do
      user = User.lock("FOR NO KEY UPDATE").find_by(id: actor_id)
      session = Session.lock.find_by(id: snapshot.first, user_id: actor_id)
      unless user&.active? && session && !session.restricted? &&
          [ session.id, session.selected_shop_id, session.shop_context_version ] == snapshot &&
          session.selected_shop_id == tenant_id && valid_age?(user, session)
        raise Pundit::NotAuthorizedError
      end
      ShopSelection.verify_locked_context!(session)
      shop = Shop.lock.find_by(id: tenant_id)
      raise Pundit::NotAuthorizedError unless shop && shop.closed_at.nil?

      ShopStaffMembership.where(shop_id: shop.id, user_id: user.id).order(:id).lock.load
      membership_ids = ShopStaffMembership.where(shop_id: shop.id, user_id: user.id).select(:id)
      ShopStaffPermission.where(shop_id: shop.id, shop_staff_membership_id: membership_ids).order(:id).lock.load
      access = ShopAccess.for(user: user, shop: shop)
      unless access && (access.owner? ? user.seller? : access.allows?("deliveries"))
        raise Pundit::NotAuthorizedError
      end

      # Deliberately do not load financial columns or invoke the sales workflow.
      order = Order.select(:id, :shop_id, :status, :anonymized_at, :professional_customer_id)
        .where(shop_id: shop.id).lock.find(order_id)
      if order.anonymized_at || order.professional_customer_id
        raise BillingB2cHandover::Invalid, "Only non-anonymized, non-professional orders are supported"
      end
      items = OrderItem.select(:id, :shop_id, :order_id, :quantity)
        .where(shop_id: shop.id, order_id: order.id).order(:id).lock.to_a
      Current.set(session: session, shop_access: access) { yield user, order, items }
    end
  end

  def self.valid_age?(user, session)
    now = Time.current
    if user.platform_admin?
      session.created_at > now - Session::ADMIN_MAX_AGE &&
        (session.last_activity_at || session.created_at) > now - Session::ADMIN_IDLE_TIMEOUT &&
        session.mfa_verified_at.present?
    else
      session.created_at > now - Session::ORDINARY_MAX_AGE
    end
  end
  private_class_method :valid_age?
end

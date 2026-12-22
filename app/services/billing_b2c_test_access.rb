require Rails.root.join("lib/billing_isolated_schema_guard")

class BillingB2cTestAccess
  FLAGS = %w[BILLING_B2C_INVENTORY_TEST BILLING_B2C_FACTS_TEST].freeze

  def self.with_order!(order_id:, actor:, flag:)
    BillingIsolatedSchemaGuard.verify!
    raise "B2C test access requires explicit opt-in" unless FLAGS.include?(flag) && ENV[flag] == "1"

    shop = Shop.find_by(id: ActsAsTenant.current_tenant&.id)
    session = Session.find_by(id: Current.session&.id, user_id: actor&.id)
    user = User.find_by(id: actor&.id)
    raise Pundit::NotAuthorizedError unless shop && user&.active? && session &&
      !session.restricted? && session.selected_shop_id == shop.id && shop.closed_at.nil?

    ShopSelection.verify_locked_context!(session)
    expired = if user.platform_admin?
      session.created_at <= Session::ADMIN_MAX_AGE.ago ||
        (session.last_activity_at || session.created_at) <= Session::ADMIN_IDLE_TIMEOUT.ago ||
        session.mfa_verified_at.nil?
    else
      session.created_at <= Session::ORDINARY_MAX_AGE.ago
    end
    raise Pundit::NotAuthorizedError if expired || !user.personal_history_access?

    Current.set(session: session, shop_access: nil) do
      access = ShopAccess.for(user: user, shop: shop)
      raise Pundit::NotAuthorizedError unless access && (access.owner? || access.allows?("orders"))

      order = Order.where(shop_id: shop.id).includes(:order_items).find(order_id)
      raise Pundit::NotAuthorizedError unless SellerOrderPolicy.new(user, order).show?

      yield order
    end
  end
end

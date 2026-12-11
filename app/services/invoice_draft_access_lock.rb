class InvoiceDraftAccessLock
  def self.read(draft:)
    user_id = Current.user.id
    session_id = Current.session.id
    InvoiceDraft.transaction do
      user = User.lock("FOR SHARE").find(user_id)
      session = Session.lock.find_by(id: session_id, user_id: user_id)
      raise Pundit::NotAuthorizedError unless user.active? && session&.resume!

      shop = Shop.lock("FOR SHARE").find(draft.shop_id)
      draft = InvoiceDraft.lock("FOR SHARE").find_by!(id: draft.id, shop_id: shop.id)
      lock_customer!(shop_id: shop.id, customer_id: draft.professional_customer_id, user_id: user.id)
      Current.set(session: session) do
        Current.set(shop_access: ShopAccess.resolve(user: user)) { yield }
      end
    end
  end

  def self.lock_customer!(shop_id:, customer_id:, user_id:)
    return if customer_id.nil?

    customer = ProfessionalCustomer.lock.find_by!(id: customer_id, shop_id: shop_id)

    ProfessionalCustomerAccess.lock.where(shop_id: shop_id, professional_customer_id: customer.id, user_id: user_id).load
    customer
  end
end

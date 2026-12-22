class InvoiceDraftAccessLock
  def self.read(draft:)
    read_access(shop_id: draft.shop_id) do |user, shop|
      draft = InvoiceDraft.lock("FOR SHARE").find_by!(id: draft.id, shop_id: shop.id)
      lock_customer!(shop_id: shop.id, customer_id: draft.professional_customer_id, user_id: user.id)
      yield
    end
  end

  def self.read_delivery_note(note:)
    read_access(shop_id: note.shop_id) do |user, shop|
      note = DeliveryNote.lock("FOR SHARE").find_by!(id: note.id, shop_id: shop.id)
      lock_customer!(shop_id: shop.id, customer_id: note.professional_customer_id, user_id: user.id)
      yield
    end
  end

  def self.lock_customer!(shop_id:, customer_id:, user_id:)
    return if customer_id.nil?

    customer = ProfessionalCustomer.lock.find_by!(id: customer_id, shop_id: shop_id)

    ProfessionalCustomerAccess.lock.where(shop_id: shop_id, professional_customer_id: customer.id, user_id: user_id).load
    customer
  end

  def self.read_access(shop_id:)
    user_id = Current.user.id
    session_id = Current.session.id
    InvoiceDraft.transaction do
      user = User.lock("FOR SHARE").find(user_id)
      session = Session.lock.find_by(id: session_id, user_id: user_id)
      raise Pundit::NotAuthorizedError unless user.active? && session&.resume!

      shop = Shop.lock("FOR SHARE").find(shop_id)
      Current.set(session: session) do
        Current.set(shop_access: ShopAccess.resolve(user: user)) { yield user, shop }
      end
    end
  end
  private_class_method :read_access
end

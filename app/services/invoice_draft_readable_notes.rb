class InvoiceDraftReadableNotes
  def self.restrict(scope, user:)
    return scope if user&.email_verified?

    access = ShopAccess.resolve(user: user)
    if user&.active? && (access&.owner? || (access&.staff? && access.allows?("deliveries")))
      scope.where(shop_id: access.shop.id)
    else
      scope.none
    end
  end
end

class ShopSelectionPolicy < ApplicationPolicy
  def show?
    user&.active? && (ShopAccess.available(user:).exists? ||
      (Current.session&.user_id == user.id && Current.session.shop_context_version.positive?))
  end

  def update?
    user&.active? && ShopAccess.available(user:).exists?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      ShopAccess.available(user:)
    end
  end
end

class CommunicationDeliveryPausePolicy < ApplicationPolicy
  def index?
    owner?
  end

  def update?
    owner? && record.shop_id == access.shop.id
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      access = ShopAccess.resolve(user:)
      return scope.none unless user&.may_perform?(:manage_staff) && access&.owner? && access.shop.closed_at.nil?

      scope.where(shop_id: access.shop.id)
    end
  end

  private
    def access
      ShopAccess.resolve(user:)
    end

    def owner?
      user&.may_perform?(:manage_staff) && user.seller? && access&.owner? && access.shop.closed_at.nil?
    end
end

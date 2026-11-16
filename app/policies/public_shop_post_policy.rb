class PublicShopPostPolicy < ApplicationPolicy
  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.where(shop_id: Shop.where(closed_at: nil, id: Product.visible_in_catalog.select(:shop_id)).select(:id))
    end
  end
end

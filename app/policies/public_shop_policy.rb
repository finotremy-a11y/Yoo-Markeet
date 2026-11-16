class PublicShopPolicy < ApplicationPolicy
  def show?
    record.closed_at.nil? && Product.visible_in_catalog.where(shop_id: record.id).exists?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.where(closed_at: nil, id: Product.visible_in_catalog.select(:shop_id))
    end
  end
end

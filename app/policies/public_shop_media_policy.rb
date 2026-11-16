class PublicShopMediaPolicy < ApplicationPolicy
  def show?
    return false unless record.clean?

    if record.product_id
      PublicProductPolicy.new(user, record.product).show?
    else
      PublicShopPolicy.new(user, record.shop).show?
    end
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.clean.where(
        "(shop_media.product_id IS NULL AND shop_media.shop_id IN (?)) OR " \
        "(shop_media.product_id IS NOT NULL AND shop_media.product_id IN (?))",
        PublicShopPolicy::Scope.new(user, Shop).resolve.select(:id),
        PublicProductPolicy::Scope.new(user, Product).resolve.select(:id)
      )
    end
  end
end

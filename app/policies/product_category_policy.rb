class ProductCategoryPolicy < ApplicationPolicy
  def select?
    catalog_access? && record.archived_at.nil?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      access = ShopAccess.resolve(user:)
      if user&.active? && Current.session&.user_id == user.id &&
          access&.shop&.closed_at.nil? && access&.allows?(:catalog)
        scope.active
      else
        scope.none
      end
    end
  end

  private
    def catalog_access?
      access = ShopAccess.resolve(user:)
      user&.active? && Current.session&.user_id == user.id &&
        access && access.shop.closed_at.nil? && access.allows?(:catalog)
    end
end

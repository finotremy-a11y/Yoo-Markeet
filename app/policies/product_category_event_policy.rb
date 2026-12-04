class ProductCategoryEventPolicy < ApplicationPolicy
  def index?
    ProductCategoryManagement.enabled? && AdminProductCategoryPolicy.new(user, ProductCategory).index?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      ProductCategoryEventPolicy.new(user, ProductCategoryEvent).index? ? scope.all : scope.none
    end
  end
end

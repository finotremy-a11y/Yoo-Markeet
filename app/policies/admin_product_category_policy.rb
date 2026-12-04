class AdminProductCategoryPolicy < ApplicationPolicy
  def index?
    admin?
  end

  def create?
    admin? && ProductCategoryManagement.enabled?
  end

  alias_method :update?, :create?
  alias_method :archive?, :create?

  class Scope < ApplicationPolicy::Scope
    def resolve
      AdminProductCategoryPolicy.new(user, ProductCategory).index? ? scope.all : scope.none
    end
  end

  private
    def admin?
      RetentionHold.authorize!(user)
      true
    rescue SecurityError
      false
    end
end

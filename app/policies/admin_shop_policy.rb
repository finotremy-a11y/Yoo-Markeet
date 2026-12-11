class AdminShopPolicy < ApplicationPolicy
  def index?
    RetentionHold.authorize!(user)
    true
  rescue SecurityError
    false
  end

  alias_method :access?, :index?

  class Scope < ApplicationPolicy::Scope
    def resolve
      AdminShopPolicy.new(user, Shop).index? ? scope.all : scope.none
    end
  end
end

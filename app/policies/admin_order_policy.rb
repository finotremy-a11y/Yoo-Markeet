class AdminOrderPolicy < ApplicationPolicy
  def index?
    RetentionHold.authorize!(user)
    true
  rescue SecurityError
    false
  end

  alias_method :show?, :index?
  alias_method :access?, :index?

  class Scope < ApplicationPolicy::Scope
    def resolve
      AdminOrderPolicy.new(user, Order).index? ? scope.all : scope.none
    end
  end
end

class AdminFulfillmentPointPolicy < ApplicationPolicy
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
      AdminFulfillmentPointPolicy.new(user, FulfillmentPoint).index? ? scope.all : scope.none
    end
  end
end

class AdminAccountPolicy < ApplicationPolicy
  def index?
    RetentionHold.authorize!(user)
    true
  rescue SecurityError
    false
  end

  alias_method :access?, :index?

  class Scope < ApplicationPolicy::Scope
    def resolve
      AdminAccountPolicy.new(user, User).index? ? scope.all : scope.none
    end
  end
end

class AccountAssistanceRequestPolicy < ApplicationPolicy
  def index?
    RetentionHold.authorize!(user)
    true
  rescue SecurityError
    false
  end

  alias_method :access?, :index?

  class Scope < ApplicationPolicy::Scope
    def resolve
      AccountAssistanceRequestPolicy.new(user, AccountAssistanceRequest).index? ? scope.all : scope.none
    end
  end
end

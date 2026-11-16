class ProductFavoritePolicy < ApplicationPolicy
  def create?
    user&.active? && record.user_id == user.id
  end

  def destroy?
    create?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      scope.where(user_id: user&.id)
    end
  end
end

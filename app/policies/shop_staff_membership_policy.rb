# Staff management screens (bloc 13, increment 2). The final decision is taken again under lock by
# ShopStaffWorkflow; these checks only decide what the current page may show or attempt.
class ShopStaffMembershipPolicy < ApplicationPolicy
  def index?
    staff_manager?(Current.shop_access)
  end

  def edit?
    update?
  end

  def update?
    staff_manager?(access) && access.may_change_staff?(record, to: [])
  end

  def destroy?
    update?
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      access = ShopAccess.resolve(user:)
      return scope.none unless user&.may_perform?(:manage_staff) && access&.allows?(:staff)

      scope.where(shop_id: access.shop.id)
    end
  end

  private
    def access
      @access ||= ShopAccess.for(user:, shop: record.shop)
    end

    def staff_manager?(shop_access)
      user&.may_perform?(:manage_staff) && shop_access&.allows?(:staff)
    end
end

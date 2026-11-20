class ShopStaffInvitationPolicy < ApplicationPolicy
  # Acceptance page: only the verified account the invitation was sent to, while it is usable.
  def show?
    user&.may_perform?(:accept_invitation) && record.recipient_email == user.email_address && record.usable?
  end

  def create?
    user&.may_perform?(:manage_staff) && access&.allows?(:staff)
  end

  def destroy?
    create? && record.pending? && access.may_invite?(record.permissions)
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
end

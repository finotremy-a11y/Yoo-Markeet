# frozen_string_literal: true

class ApplicationPolicy
  attr_reader :user, :record

  def initialize(user, record)
    @user = user
    @record = record
  end

  def index?
    false
  end

  def show?
    false
  end

  def create?
    false
  end

  def new?
    create?
  end

  def update?
    false
  end

  def edit?
    update?
  end

  def destroy?
    false
  end

  private
    # Collaborator path (bloc 13): an active membership holding `permission` in this shop only.
    def staff_permission?(shop, permission)
      user.present? && shop.present? && ShopAccess.staff_allows?(user:, shop:, permission:)
    end

  class Scope
    def initialize(user, scope)
      @user = user
      @scope = scope
    end

    def resolve
      raise NoMethodError, "You must define #resolve in #{self.class}"
    end

    private

    attr_reader :user, :scope

    # Shop of the current collaborator access when it holds one of `permissions`, otherwise nil. Owners
    # keep the scope of each policy.
    def staff_shop_id(*permissions)
      access = Current.shop_access if Current.shop_access&.user&.id == user&.id
      access ||= ShopAccess.resolve(user:)
      access.shop.id if access&.staff? && permissions.any? { access.allows?(it) }
    end
  end
end

# Access of one user to one shop, rebuilt on every request and never cached in the session.
# Rights are evaluated for this shop only: being owner of a shop and collaborator of another never
# combines the two sets of rights (PLAN_DEVELOPPEMENT.md, bloc 13).
class ShopAccess
  attr_reader :user, :shop, :role, :permissions, :membership

  def self.for(user:, shop:)
    return if user.nil? || shop.nil?
    return new(user:, shop:, role: :owner, permissions: ShopStaffPermission::KEYS) if shop.user_id == user.id
    return if shop.closed_at || !user.active?

    ActsAsTenant.with_tenant(shop) do
      membership = ShopStaffMembership.active.find_by(user_id: user.id)
      new(user:, shop:, role: :staff, permissions: membership.permission_keys, membership:) if membership
    end
  end

  def self.available(user:)
    return Shop.none unless user&.active?

    memberships = ActsAsTenant.without_tenant do
      ShopStaffMembership.active.where(user_id: user.id).select(:shop_id)
    end
    Shop.where(user_id: user.id).or(Shop.where(id: memberships, closed_at: nil)).order(:name, :id)
  end

  def self.resolve(user:)
    return if user.nil?

    session = Current.session if Current.session&.user_id == user.id
    if session&.selected_shop_id
      return self.for(user:, shop: Shop.find_by(id: session.selected_shop_id))
    end
    return if session && session.shop_context_version.positive?

    shops = available(user:).limit(2).to_a
    self.for(user:, shop: shops.sole) if shops.one?
  end

  # Collaborator path of the defensive checks repeated inside services and jobs; owner checks stay with
  # each caller because they keep their historical conditions.
  def self.staff_allows?(user:, shop:, permission:)
    access = self.for(user:, shop:)
    access.present? && access.staff? && access.allows?(permission)
  end

  def initialize(user:, shop:, role:, permissions:, membership: nil)
    @user = user
    @shop = shop
    @role = role
    @permissions = permissions.map(&:to_s).freeze
    @membership = membership
    freeze
  end

  def owner?
    role == :owner
  end

  def staff?
    role == :staff
  end

  def allows?(permission)
    key = permission.to_s
    raise ArgumentError, "Unknown shop permission: #{key}" unless ShopStaffPermission::KEYS.include?(key)

    owner? || (permissions.include?(key) &&
      ShopStaffPermission::REQUIREMENTS.fetch(key, []).all? { permissions.include?(_1) })
  end

  # Delegation rules (bloc 13, section 3 bis). `to:` is the target's resulting set ([] for a revocation).
  # Callers must hold locks on both memberships and rebuild this access after locking.
  def may_change_staff?(target, to:)
    return false unless target.is_a?(ShopStaffMembership) && target.shop_id == shop.id && target.user_id != shop.user_id

    resulting = Array(to).map(&:to_s)
    return false unless ShopStaffPermission.valid_set?(resulting)
    return true if owner?
    return false if target.user_id == user.id || target.id == membership.id

    current = ActsAsTenant.with_tenant(shop) { target.permission_keys }
    allows?(:staff) && within_delegable?(current) && within_delegable?(resulting)
  end

  def may_invite?(proposed)
    proposed = Array(proposed).map(&:to_s)
    return false unless ShopStaffPermission.valid_set?(proposed)

    owner? || (allows?(:staff) && within_delegable?(proposed))
  end

  private
    def within_delegable?(keys)
      (keys - (permissions - %w[staff])).empty?
    end
end

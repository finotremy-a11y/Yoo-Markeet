require "test_helper"

class ShopAccessTest < ActiveSupport::TestCase
  setup do
    @owner = users(:one)
    @shop = create_shop(@owner, "Ferme")
    @other_owner = users(:two)
    @other_shop = create_shop(@other_owner, "Autre ferme")
    @staff = User.create!(email_address: "staff@example.com", password: "password-long-enough")
    @manager = User.create!(email_address: "manager@example.com", password: "password-long-enough")
  end

  test "owner gets every permission of their own shop only" do
    access = ShopAccess.for(user: @owner, shop: @shop)
    assert access.owner?
    assert ShopStaffPermission::KEYS.all? { access.allows?(_1) }
    assert_nil ShopAccess.for(user: @owner, shop: @other_shop)
    assert_raises(ArgumentError) { access.allows?(:unknown) }
  end

  test "active collaborator only gets granted permissions and loses them on revocation" do
    membership = add_staff(@shop, @staff, %w[catalog])
    access = ShopAccess.for(user: @staff, shop: @shop)
    assert access.staff?
    assert access.allows?(:catalog)
    assert_not access.allows?(:orders)
    assert_nil ShopAccess.for(user: @staff, shop: @other_shop)

    ActsAsTenant.with_tenant(@shop) do
      membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @owner)
    end
    assert_nil ShopAccess.for(user: @staff, shop: @shop)
    assert_nil ShopAccess.resolve(user: @staff)
  end

  test "closed shop refuses collaborators but keeps its owner" do
    add_staff(@shop, @staff, %w[catalog])
    @shop.update_column(:closed_at, Time.current)
    assert_nil ShopAccess.for(user: @staff, shop: @shop)
    assert ShopAccess.for(user: @owner, shop: @shop).owner?
  end

  test "owner of one shop and collaborator of another never combines rights" do
    add_staff(@other_shop, @owner, %w[catalog])
    Current.session = @owner.sessions.create!
    assert_nil ShopAccess.resolve(user: @owner)

    Current.session.update!(selected_shop_id: @shop.id, shop_context_version: 1)
    assert ShopAccess.resolve(user: @owner).owner?

    Current.session.update!(selected_shop_id: @other_shop.id, shop_context_version: 2)
    staff_access = ShopAccess.resolve(user: @owner)
    assert staff_access.staff?
    assert_equal @other_shop, staff_access.shop
    assert_not staff_access.allows?(:orders)
  ensure
    Current.reset
  end

  test "resolve picks a single active membership and nothing when ambiguous" do
    add_staff(@shop, @staff, %w[catalog])
    assert_equal @shop, ShopAccess.resolve(user: @staff).shop
    add_staff(@other_shop, @staff, %w[orders])
    assert_nil ShopAccess.resolve(user: @staff)
  end

  test "manager may only change collaborators within their own delegable permissions" do
    manager = add_staff(@shop, @manager, %w[staff catalog stock])
    target = add_staff(@shop, @staff, %w[catalog])
    access = ShopAccess.for(user: @manager, shop: @shop)

    assert access.may_change_staff?(target, to: %w[catalog stock])
    assert access.may_change_staff?(target, to: [])
    assert_not access.may_change_staff?(target, to: %w[catalog staff]), "cannot grant staff"
    assert_not access.may_change_staff?(target, to: %w[orders]), "cannot grant a permission they lack"
    assert_not access.may_change_staff?(manager, to: %w[catalog]), "cannot change themselves"
    assert_not access.may_change_staff?(target, to: %w[invoice_drafts]), "prerequisite missing"
  end

  test "only the owner may change another manager or a collaborator with wider rights" do
    add_staff(@shop, @manager, %w[staff catalog])
    other_manager = add_staff(@shop, @staff, %w[staff catalog])
    wider = add_staff(@shop, User.create!(email_address: "wide@example.com", password: "password-long-enough"),
      %w[catalog orders])
    access = ShopAccess.for(user: @manager, shop: @shop)

    assert_not access.may_change_staff?(other_manager, to: [])
    assert_not access.may_change_staff?(wider, to: []), "even a withdrawal is refused"
    assert_not access.may_change_staff?(wider, to: %w[catalog])
    owner_access = ShopAccess.for(user: @owner, shop: @shop)
    assert owner_access.may_change_staff?(other_manager, to: [])
    assert owner_access.may_change_staff?(wider, to: %w[catalog])
  end

  test "nobody may change staff of another shop and a manager invites within their scope" do
    foreign = add_staff(@other_shop, @staff, %w[catalog])
    assert_not ShopAccess.for(user: @owner, shop: @shop).may_change_staff?(foreign, to: [])

    add_staff(@shop, @manager, %w[staff catalog professional_customers])
    access = ShopAccess.for(user: @manager, shop: @shop)
    assert access.may_invite?(%w[catalog])
    assert_not access.may_invite?(%w[orders])
    assert_not access.may_invite?(%w[staff])
    assert_not access.may_invite?(%w[invoice_drafts])
    assert_not ShopAccess.for(user: @staff, shop: @other_shop).may_invite?(%w[catalog])
  end

  test "database refuses inconsistent memberships, permissions and events" do
    membership = add_staff(@shop, @staff, %w[catalog])
    ActsAsTenant.with_tenant(@shop) do
      assert_db_refuses(ActiveRecord::StatementInvalid) { membership.update_column(:status, "paused") }
      assert_db_refuses(ActiveRecord::StatementInvalid) { membership.update_column(:revoked_at, Time.current) }
      assert_db_refuses(ActiveRecord::StatementInvalid) do
        ShopStaffPermission.insert!({ shop_id: @shop.id, shop_staff_membership_id: membership.id, permission: "everything",
          granted_by_id: @owner.id, granted_at: Time.current })
      end
      assert_db_refuses(ActiveRecord::RecordNotUnique) do
        ShopStaffPermission.insert!({ shop_id: @shop.id, shop_staff_membership_id: membership.id, permission: "catalog",
          granted_by_id: @owner.id, granted_at: Time.current })
      end
      assert_db_refuses(ActiveRecord::StatementInvalid) do
        ShopStaffEvent.insert!({ shop_id: @shop.id, actor_id: @owner.id, action: "granted", occurred_at: Time.current })
      end
    end
    assert_db_refuses(ActiveRecord::InvalidForeignKey) do
      ActsAsTenant.with_tenant(@other_shop) do
        ShopStaffPermission.insert!({ shop_id: @other_shop.id, shop_staff_membership_id: membership.id,
          permission: "orders", granted_by_id: @other_owner.id, granted_at: Time.current })
      end
    end
    assert_db_refuses(ActiveRecord::RecordNotUnique) do
      ActsAsTenant.with_tenant(@shop) { ShopStaffMembership.insert!({ shop_id: @shop.id, user_id: @staff.id, accepted_at: Time.current }) }
    end
  end

  test "models refuse the owner as staff, missing prerequisites and edits of the history" do
    ActsAsTenant.with_tenant(@shop) do
      assert_not ShopStaffMembership.new(user: @owner, accepted_at: Time.current).valid?
      membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      permission = membership.permissions.new(permission: "invoice_drafts", granted_by: @owner, granted_at: Time.current)
      assert_not permission.valid?

      event = ShopStaffEvent.create!(actor: @owner, subject_user: @staff, shop_staff_membership: membership,
        action: "accepted", occurred_at: Time.current)
      assert_raises(ActiveRecord::ReadOnlyRecord) { event.update!(action: "revoked") }
      assert_raises(ActiveRecord::ReadOnlyRecord) { event.destroy! }
    end
  end

  private
    def assert_db_refuses(error, &block)
      assert_raises(error) { ActiveRecord::Base.transaction(requires_new: true, &block) }
    end

    def create_shop(user, name)
      application = SellerApplication.create!(user:, status: "accepted")
      user.update!(seller: true)
      Shop.create!(user:, seller_application: application, name:)
    end

    def add_staff(shop, user, permissions)
      ActsAsTenant.with_tenant(shop) do
        membership = ShopStaffMembership.create!(user:, accepted_at: Time.current)
        permissions.each do |key|
          membership.permissions.create!(permission: key, granted_by: shop.user, granted_at: Time.current)
        end
        membership
      end
    end
end

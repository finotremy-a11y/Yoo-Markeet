require "test_helper"

class ShopSelectionTest < ActiveSupport::TestCase
  setup do
    @owner = users(:one)
    @other_owner = users(:two)
    @shop = create_shop(@owner, "A")
    @other_shop = create_shop(@other_owner, "B")
    ActsAsTenant.with_tenant(@other_shop) do
      membership = ShopStaffMembership.create!(user: @owner, accepted_at: Time.current)
      membership.permissions.create!(permission: "catalog", granted_by: @other_owner, granted_at: Time.current)
    end
    @session = @owner.sessions.create!
    Current.session = @session
  end

  teardown do
    Current.reset
    ActsAsTenant.current_tenant = nil
  end

  test "switches A to B to A without combining roles and rejects an old version" do
    select(@shop, 0)
    assert ShopAccess.resolve(user: @owner).owner?
    select(@other_shop, 2)
    access = ShopAccess.resolve(user: @owner)
    assert access.staff?
    assert access.allows?(:catalog)
    assert_not access.allows?(:orders)
    select(@shop, 3)
    assert ShopAccess.resolve(user: @owner).owner?
    assert_raises(ShopSelection::StaleContext) { select(@other_shop, 2) }
    assert_equal @shop.id, @session.reload.selected_shop_id
    assert_equal 4, @session.shop_context_version
  end

  test "rejects a foreign shop, invalid identifiers and another user's session" do
    stranger = User.create!(email_address: "selector-stranger@example.com", password: "password")
    foreign_shop = create_shop(stranger, "C")
    assert_raises(ShopSelection::InvalidSelection) { select(foreign_shop, 0) }
    [ "invalid", "9223372036854775808", "" ].each do |id|
      assert_raises(ShopSelection::InvalidSelection) do
        ShopSelection.select!(user: @owner, session: @session, shop_id: id, version: 0)
      end
    end
    assert_raises(ShopSelection::InvalidSelection) do
      ShopSelection.select!(user: stranger, session: @session, shop_id: foreign_shop.id, version: 0)
    end
    assert_nil @session.reload.selected_shop_id
  end

  test "a revoked selection never falls back to the owner's shop" do
    select(@other_shop, 0)
    ActsAsTenant.with_tenant(@other_shop) do
      membership = ShopStaffMembership.find_by!(user: @owner)
      membership.update!(status: "revoked", revoked_at: Time.current, revoked_by: @other_owner)
    end
    assert_nil ShopAccess.resolve(user: @owner)
    assert_raises(ShopSelection::InvalidSelection) { select(@other_shop, 2) }
    assert_equal @other_shop.id, @session.reload.selected_shop_id
  end

  test "the owner can select their closed shop for existing historical access" do
    @shop.update!(closed_at: Time.current)
    select(@shop, 0)
    assert ShopAccess.resolve(user: @owner).owner?
  end

  test "an existing version-zero selection is marked as initialized without changing shops" do
    @session.update!(selected_shop_id: @shop.id)
    ShopSelection.bootstrap!(user: @owner, session: @session)
    assert_equal @shop.id, @session.reload.selected_shop_id
    assert_equal 1, @session.shop_context_version
  end

  test "the session lock is released when the guarded action raises" do
    assert_raises(RuntimeError) do
      ShopSelection.with_context_lock(@session.id) { raise "interrupted action" }
    end
    assert_nothing_raised { ShopSelection.with_context_lock(@session.id) { nil } }
  end

  private
    def create_shop(user, name)
      application = SellerApplication.create!(user:, status: "accepted")
      user.update!(seller: true)
      Shop.create!(user:, seller_application: application, name:)
    end

    def select(shop, version)
      ShopSelection.select!(user: @owner, session: @session, shop_id: shop.id, version:)
    end
end

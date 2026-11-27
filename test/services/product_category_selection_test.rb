require "test_helper"

class ProductCategorySelectionTest < ActiveSupport::TestCase
  setup do
    @owner = users(:one)
    application = SellerApplication.create!(user: @owner, status: "accepted")
    @owner.update!(seller: true)
    @shop = Shop.create!(user: @owner, seller_application: application, name: "Ferme")
    @category = ProductCategory.create!(name: "Fruits")
    @archived = ProductCategory.create!(name: "Ancienne", archived_at: Time.current)
    @staff = users(:two)
    ActsAsTenant.with_tenant(@shop) do
      @product = Product.create!(name: "Pomme", category: "Texte historique")
      @membership = ShopStaffMembership.create!(user: @staff, accepted_at: Time.current)
      @membership.permissions.create!(permission: "catalog", granted_by: @owner, granted_at: Time.current)
    end
    Current.session = @staff.sessions.create!
  end

  teardown { Current.reset }

  test "catalog staff may select or clear a global category without altering legacy text" do
    ActsAsTenant.with_tenant(@shop) do
      assert_equal [ @category.id ], ProductCategoryPolicy::Scope.new(@staff, ProductCategory).resolve.pluck(:id)
      assert ProductCategoryPolicy.new(@staff, @category).select?
      assert_not ProductCategoryPolicy.new(@staff, @category).create?
      assert_not ProductCategoryPolicy.new(@staff, @category).update?
      assert_not ProductCategoryPolicy.new(@staff, @category).destroy?
      ProductCategorySelection.save!(product: @product, actor: @staff, category_id: @category.id.to_s)
      assert_equal @category.id, @product.reload.product_category_id
      ProductCategorySelection.save!(product: @product, actor: @staff, category_id: "")
      assert_nil @product.reload.product_category_id
      assert_equal "Texte historique", @product.category
    end
  end

  test "malformed unknown and archived choices never save other product changes" do
    ActsAsTenant.with_tenant(@shop) do
      [ @archived.id, -1, "1garbage", [ @category.id ], { id: @category.id }, "9223372036854775808" ].each do |id|
        @product.reload.name = "Non enregistré"
        assert_raises(ActiveRecord::RecordInvalid) do
          ProductCategorySelection.save!(product: @product, actor: @staff, category_id: id)
        end
        assert_equal "Pomme", @product.reload.name
        assert_nil @product.product_category_id
      end
    end
  end

  test "withdrawn catalog permission removes choices and refuses saving even a blank selection" do
    ActsAsTenant.with_tenant(@shop) do
      @membership.permissions.where(permission: "catalog").delete_all
      assert_empty ProductCategoryPolicy::Scope.new(@staff, ProductCategory).resolve
      assert_not ProductCategoryPolicy.new(@staff, @category).select?
      assert_raises(Pundit::NotAuthorizedError) do
        ProductCategorySelection.save!(product: @product, actor: @staff, category_id: "")
      end
      assert_nil @product.reload.product_category_id
    end
  end

  test "tenant mismatch selected shop mismatch and revoked sessions are refused" do
    assert_raises(Pundit::NotAuthorizedError) do
      ProductCategorySelection.save!(product: @product, actor: @staff, category_id: @category.id)
    end
    other_owner = User.create!(email_address: "category-other@example.com", password: "password-long-enough",
      email_verified_at: Time.current, seller: true)
    application = SellerApplication.create!(user: other_owner, status: "accepted")
    other_shop = Shop.create!(user: other_owner, seller_application: application, name: "Autre ferme")
    Current.session.update!(selected_shop_id: other_shop.id, shop_context_version: 2)
    ActsAsTenant.with_tenant(@shop) do
      assert_raises(Pundit::NotAuthorizedError) do
        ProductCategorySelection.save!(product: @product, actor: @staff, category_id: @category.id)
      end
      Current.session.update!(selected_shop_id: @shop.id)
      Current.session.destroy!
      assert_raises(Pundit::NotAuthorizedError) do
        ProductCategorySelection.save!(product: @product, actor: @staff, category_id: @category.id)
      end
      assert_nil @product.reload.product_category_id
    end
  end
end

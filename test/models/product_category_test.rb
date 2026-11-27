require "test_helper"

# == Schema Information
#
# Table name: product_categories
#
#  id          :bigint           not null, primary key
#  archived_at :datetime
#  name        :string(200)      not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#
# Indexes
#
#  index_product_categories_on_archived_at  (archived_at)
#  index_product_categories_on_lower_name   (lower((name)::text)) UNIQUE
#
class ProductCategoryTest < ActiveSupport::TestCase
  setup do
    @category = ProductCategory.create!(name: "Fruits")
    @shop = create_shop(users(:one), "Ferme")
    @other_shop = create_shop(users(:two), "Autre ferme")
  end

  test "names are trimmed and unique without folding accents" do
    assert_equal "Epicerie", ProductCategory.create!(name: "  Epicerie  ").name
    assert ProductCategory.new(name: "Épicerie").valid?
    assert_not ProductCategory.new(name: " fruits ").valid?
    assert_not ProductCategory.new(name: " \t ").valid?
    assert_not ProductCategory.new(name: "x" * 201).valid?
  end

  test "database rejects case duplicates, blank names and invalid category references" do
    assert_db_refuses(ActiveRecord::RecordNotUnique) do
      ProductCategory.insert!({ name: "FRUITS" })
    end
    assert_db_refuses(ActiveRecord::StatementInvalid) do
      ProductCategory.insert!({ name: " " })
    end
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme")
      assert_db_refuses(ActiveRecord::InvalidForeignKey) do
        product.update_column(:product_category_id, -1)
      end
    end
  end

  test "category is optional and assignment never rewrites the legacy text" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", category: "Ancien classement")
      assert_nil product.product_category_id
      product.update!(product_category: @category)
      @category.update!(name: "Fruits frais")
      assert_equal "Ancien classement", product.reload.category
      assert_equal @category.id, product.product_category_id
      product.update!(product_category: nil)
      assert_equal "Ancien classement", product.reload.category
    end
  end

  test "a global category is shared but products remain scoped to their shop" do
    product = ActsAsTenant.with_tenant(@shop) do
      Product.create!(name: "Pomme", product_category: @category)
    end
    ActsAsTenant.with_tenant(@other_shop) do
      other = Product.create!(name: "Poire", product_category: @category)
      assert_equal [ other.id ], @category.products.pluck(:id)
      assert_raises(ActiveRecord::RecordNotFound) { Product.find(product.id) }
    end
    assert_equal @category, ProductCategory.find(@category.id)
    assert_raises(ActsAsTenant::Errors::NoTenantSet) { Product.count }
  end

  test "archival keeps existing assignments editable but refuses new assignments" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", product_category: @category)
      @category.update!(archived_at: Time.current)
      assert_not ProductCategory.active.exists?(@category.id)
      product.update!(name: "Pomme ancienne")
      assert_equal @category.id, product.reload.product_category_id
      rejected = Product.new(name: "Poire", product_category: @category)
      assert_not rejected.save
      assert rejected.errors.of_kind?(:product_category, :inactive)
      product.update!(product_category: nil)
      assert_not product.update(product_category: @category)
    end
  end

  test "assignment rechecks archival even with stale associations and skipped validations" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.new(name: "Pomme", product_category: @category)
      assert product.valid?
      ProductCategory.find(@category.id).update!(archived_at: Time.current)
      assert_no_difference "Product.count" do
        assert_not product.save(validate: false)
      end
      assert product.errors.of_kind?(:product_category, :inactive)
    end
  end

  test "archival rather than destruction is required and the foreign key protects used categories" do
    assert_not @category.destroy
    assert @category.errors.of_kind?(:base, :archive_instead)
    ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", product_category: @category) }
    assert_db_refuses(ActiveRecord::StatementInvalid) { @category.delete }
  end

  private
    def create_shop(owner, name)
      application = SellerApplication.create!(user: owner, status: "accepted")
      owner.update!(seller: true)
      Shop.create!(user: owner, seller_application: application, name:)
    end

    def assert_db_refuses(error_class, &block)
      assert_raises(error_class) do
        ActiveRecord::Base.transaction(requires_new: true, &block)
      end
    end
end

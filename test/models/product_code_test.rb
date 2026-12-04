require "test_helper"

class ProductCodeTest < ActiveSupport::TestCase
  setup do
    @shop = create_shop(users(:one), "Ferme")
    @other_shop = create_shop(users(:two), "Autre ferme")
  end

  test "codes are optional, normalized, case sensitive and unique within each shop" do
    ActsAsTenant.with_tenant(@shop) do
      assert_nil Product.create!(name: "Sans code", code: "  ").code
      assert_equal "001/LOT", Product.create!(name: "Un", code: " 001/LOT ").code
      assert Product.create!(name: "Deux", code: "001/lot")
      duplicate = Product.new(name: "Doublon", code: "001/LOT")
      assert_not duplicate.valid?
      assert duplicate.errors.of_kind?(:code, :taken)
    end
    ActsAsTenant.with_tenant(@other_shop) do
      assert_equal "001/LOT", Product.create!(name: "Autre boutique", code: "001/LOT").code
    end
  end

  test "format is checked by the model and database" do
    ActsAsTenant.with_tenant(@shop) do
      [ "A", "A" * 100, "FRUIT-001", "A_12", "001/LOT" ].each do |code|
        assert Product.new(name: "Valide", code:).valid?, code
      end
      [ "A" * 101, "-LOT", "Pomme bio", "ÉTÉ", "A\nB", "\0A" ].each do |code|
        product = Product.new(name: "Invalide", code:)
        assert_not product.valid?, code.inspect
        assert product.errors.of_kind?(:code, :invalid)
      end
      assert_db_refuses(ActiveRecord::StatementInvalid) { Product.insert!({ shop_id: @shop.id, name: "Invalide", code: "-LOT" }) }
      Product.create!(name: "Unique", code: "CODE")
      assert_db_refuses(ActiveRecord::RecordNotUnique) { Product.insert!({ shop_id: @shop.id, name: "Doublon", code: "CODE" }) }
    end
  end

  test "a code can be assigned once and cannot be changed or cleared" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme")
      product.update!(code: " P01 ")
      assert_equal "P01", product.reload.code
      product.update!(name: "Pomme verte")
      [ "P02", "", nil ].each do |code|
        assert_not product.update(code:)
        assert product.errors.of_kind?(:code, :immutable)
        assert_equal "P01", product.reload.code
      end
      product.code = "P02"
      assert_raises(ActiveRecord::RecordInvalid) { product.save!(validate: false) }
      assert_equal "P01", product.reload.code
    end
  end

  test "a stale product cannot overwrite a code assigned since it was loaded" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme")
      stale = Product.find(product.id)
      product.update!(code: "P01")
      stale.code = "P02"
      assert_raises(ActiveRecord::RecordInvalid) { stale.save! }
      assert stale.errors.of_kind?(:code, :immutable)
      assert_equal "P01", product.reload.code
    end
  end

  private
    def create_shop(owner, name)
      application = SellerApplication.create!(user: owner, status: "accepted")
      owner.update!(seller: true)
      Shop.create!(user: owner, seller_application: application, name:)
    end

    def assert_db_refuses(error_class, &block)
      assert_raises(error_class) { ActiveRecord::Base.transaction(requires_new: true, &block) }
    end
end

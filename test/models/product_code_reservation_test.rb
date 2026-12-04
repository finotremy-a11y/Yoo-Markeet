require "test_helper"

class ProductCodeReservationTest < ActiveSupport::TestCase
  setup do
    @shop = create_shop(users(:one), "Ferme")
    @other_shop = create_shop(users(:two), "Autre ferme")
    @actor = users(:one)
  end

  test "initial and later code assignments reserve exactly once" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", code: " P01 ")
      assert_equal [ "P01" ], ProductCodeReservation.where(product: product).pluck(:code)
      product.update!(name: "Pomme verte")
      assert_equal 1, ProductCodeReservation.where(product: product).count

      other = Product.create!(name: "Poire")
      assert_empty ProductCodeReservation.where(product: other)
      other.update!(code: "P02")
      assert_equal [ "P02" ], ProductCodeReservation.where(product: other).pluck(:code)
      assert_not other.update(code: "P03")
    end
  end

  test "current and retired codes cannot be claimed by another product in the same shop" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", code: "OLD")
      ProductCodeReservation.create!(shop: @shop, product: product, code: "NEW")
      product.update_columns(code: "NEW")

      assert_not Product.new(name: "Doublon", code: "NEW").valid?
      assert_no_difference "Product.count" do
        assert_raises(ActiveRecord::RecordInvalid) { Product.create!(name: "Ancien code", code: "OLD") }
      end
      assert_db_refuses(ActiveRecord::RecordNotUnique) do
        ProductCodeReservation.insert!({ shop_id: @shop.id, product_id: product.id, code: "OLD" })
      end
    end
    ActsAsTenant.with_tenant(@other_shop) do
      assert_equal "OLD", Product.create!(name: "Autre ferme", code: "OLD").code
    end
  end

  test "database enforces tenant, format and current reservation even without callbacks" do
    product = ActsAsTenant.with_tenant(@shop) { Product.create!(name: "Pomme", code: "P01") }
    ActsAsTenant.with_tenant(@other_shop) do
      assert_empty ProductCodeReservation.where(product_id: product.id)
      invalid = ProductCodeReservation.new(shop: @other_shop, product_id: product.id, code: "OTHER")
      assert_not invalid.valid?
      assert_db_refuses(ActiveRecord::InvalidForeignKey) do
        ProductCodeReservation.insert!({ shop_id: @other_shop.id, product_id: product.id, code: "OTHER" })
      end
    end
    ActsAsTenant.with_tenant(@shop) do
      assert_db_refuses(ActiveRecord::StatementInvalid) do
        ProductCodeReservation.insert!({ shop_id: @shop.id, product_id: product.id, code: "-INVALID" })
      end
      assert_db_refuses(ActiveRecord::InvalidForeignKey) do
        product.update_columns(code: "UNRESERVED")
        ActiveRecord::Base.connection.execute("SET CONSTRAINTS fk_products_current_code_reservation IMMEDIATE")
      end
      assert_equal "P01", product.reload.code
    end
  end

  test "current code foreign key is deferred until the reservation is created" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme")
      ActiveRecord::Base.transaction(requires_new: true) do
        product.update_columns(code: "LATER")
        ProductCodeReservation.create!(shop: @shop, product: product, code: "LATER")
        ActiveRecord::Base.connection.execute("SET CONSTRAINTS fk_products_current_code_reservation IMMEDIATE")
        ActiveRecord::Base.connection.execute("SET CONSTRAINTS fk_products_current_code_reservation DEFERRED")
      end
      assert_equal "LATER", product.reload.code
    end
  end

  test "corrections require both codes reserved for the same product and a trimmed reason" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", code: "OLD")
      ProductCodeReservation.create!(shop: @shop, product: product, code: "NEW")
      correction = ProductCodeCorrection.create!(
        shop: @shop, product: product, actor: @actor, previous_code: "OLD", new_code: "NEW",
        reason: "  Correction justifiée  ", request_reference: SecureRandom.uuid
      )
      assert_equal "Correction justifiée", correction.reason
      invalid = ProductCodeCorrection.new(
        shop: @shop, product: product, actor: @actor, previous_code: "OLD", new_code: "MISSING",
        reason: "court", request_reference: SecureRandom.uuid
      )
      assert_not invalid.valid?
      assert invalid.errors.of_kind?(:new_code, :invalid)
      assert invalid.errors.of_kind?(:reason, :too_short)
      assert_db_refuses(ActiveRecord::InvalidForeignKey) do
        ProductCodeCorrection.insert!({
          shop_id: @shop.id, product_id: product.id, actor_id: @actor.id, previous_code: "OLD",
          new_code: "MISSING", reason: "Correction justifiée", request_reference: SecureRandom.uuid
        })
      end
      other = Product.create!(name: "Poire", code: "OTHER")
      assert_db_refuses(ActiveRecord::InvalidForeignKey) do
        ProductCodeCorrection.insert!({
          shop_id: @shop.id, product_id: product.id, actor_id: @actor.id, previous_code: "OLD",
          new_code: other.code, reason: "Correction justifiée", request_reference: SecureRandom.uuid
        })
      end
      assert_db_refuses(ActiveRecord::InvalidForeignKey) do
        ActsAsTenant.without_tenant do
          ProductCodeCorrection.insert!({
            shop_id: @other_shop.id, product_id: product.id, actor_id: @actor.id, previous_code: "OLD",
            new_code: "NEW", reason: "Correction justifiée", request_reference: SecureRandom.uuid
          })
        end
      end
      assert_db_refuses(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.connection.execute(<<~SQL)
          INSERT INTO product_code_corrections
            (shop_id, product_id, actor_id, previous_code, new_code, reason, request_reference, created_at)
          VALUES
            (#{@shop.id}, #{product.id}, #{@actor.id}, 'OLD', 'NEW', ' non coupé ',
             '#{SecureRandom.uuid}', CURRENT_TIMESTAMP)
        SQL
      end
      assert_db_refuses(ActiveRecord::RecordNotUnique) do
        ProductCodeCorrection.insert!({
          shop_id: @shop.id, product_id: product.id, actor_id: @actor.id, previous_code: "OLD",
          new_code: "NEW", reason: "Correction justifiée", request_reference: correction.request_reference
        })
      end
    end
  end

  test "reservations and corrections are immutable through instance writes and prevent product deletion" do
    ActsAsTenant.with_tenant(@shop) do
      product = Product.create!(name: "Pomme", code: "OLD")
      reservation = ProductCodeReservation.find_by!(product: product, code: "OLD")
      ProductCodeReservation.create!(shop: @shop, product: product, code: "NEW")
      correction = ProductCodeCorrection.create!(
        shop: @shop, product: product, actor: @actor, previous_code: "OLD", new_code: "NEW",
        reason: "Correction justifiée", request_reference: SecureRandom.uuid
      )
      [ reservation, correction ].each do |record|
        assert_raises(ActiveRecord::ReadOnlyRecord) { record.update!(created_at: 1.day.ago) }
        assert_raises(ActiveRecord::ReadOnlyRecord) { record.update_columns(created_at: 1.day.ago) }
        assert_raises(ActiveRecord::ReadOnlyRecord) { record.destroy! }
        assert_raises(ActiveRecord::ReadOnlyRecord) { record.delete }
      end
      assert_db_refuses(ActiveRecord::StatementInvalid) { product.delete }
    end
  end

  private
    def create_shop(owner, name)
      application = SellerApplication.create!(user: owner, status: "accepted")
      owner.update!(seller: true)
      Shop.create!(user: owner, seller_application: application, name: name)
    end

    def assert_db_refuses(error_class, &block)
      assert_raises(error_class) { ActiveRecord::Base.transaction(requires_new: true, &block) }
    end
end

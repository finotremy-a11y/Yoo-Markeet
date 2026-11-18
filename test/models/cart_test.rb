require "test_helper"

# == Schema Information
#
# Table name: carts
#
#  id                       :bigint           not null, primary key
#  created_at               :datetime         not null
#  updated_at               :datetime         not null
#  billing_contact_id       :bigint
#  delivery_contact_id      :bigint
#  group_delivery_id        :bigint
#  ordering_contact_id      :bigint
#  professional_customer_id :bigint
#  shop_id                  :bigint           not null
#  user_id                  :bigint           not null
#
# Indexes
#
#  index_carts_on_billing_contact_id        (billing_contact_id)
#  index_carts_on_delivery_contact_id       (delivery_contact_id)
#  index_carts_on_group_delivery_id         (group_delivery_id)
#  index_carts_on_id_and_shop_id            (id,shop_id) UNIQUE
#  index_carts_on_ordering_contact_id       (ordering_contact_id)
#  index_carts_on_professional_customer_id  (professional_customer_id)
#  index_carts_on_shop_id                   (shop_id)
#  index_carts_on_shop_id_and_user_id       (shop_id,user_id) UNIQUE
#  index_carts_on_user_id                   (user_id)
#
# Foreign Keys
#
#  fk_rails_...  ([billing_contact_id, shop_id, professional_customer_id] => professional_contacts[id, shop_id, professional_customer_id])
#  fk_rails_...  ([delivery_contact_id, shop_id, professional_customer_id] => professional_contacts[id, shop_id, professional_customer_id])
#  fk_rails_...  ([group_delivery_id, shop_id] => group_deliveries[id, shop_id])
#  fk_rails_...  ([ordering_contact_id, shop_id, professional_customer_id] => professional_contacts[id, shop_id, professional_customer_id])
#  fk_rails_...  ([professional_customer_id, shop_id] => professional_customers[id, shop_id])
#  fk_rails_...  (shop_id => shops.id)
#  fk_rails_...  (user_id => users.id)
#
class CartTest < ActiveSupport::TestCase
  setup do
    @shops = [ users(:one), users(:two) ].map do |seller|
      application = SellerApplication.create!(user: seller, status: "accepted")
      seller.update!(seller: true)
      Shop.create!(user: seller, seller_application: application, name: "Ferme")
    end
    @buyer = User.create!(email_address: "buyer@example.com", password: "password")
    @other_buyer = User.create!(email_address: "other@example.com", password: "password")
    @products = @shops.map do |shop|
      ActsAsTenant.with_tenant(shop) do
        Product.create!(name: "Pomme", unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.25")
      end
    end
  end

  test "one cart per user and shop and one line per product are enforced in PostgreSQL" do
    ActsAsTenant.with_tenant(@shops.first) do
      cart = Cart.create!(user: @buyer)
      item = cart.cart_items.create!(product: @products.first, quantity: "0,750")
      assert_equal BigDecimal("0.750"), item.reload.quantity
      assert_raises(ActiveRecord::RecordNotUnique) do
        Cart.transaction(requires_new: true) { Cart.new(user: @buyer).save!(validate: false) }
      end
      assert_raises(ActiveRecord::RecordNotUnique) do
        CartItem.transaction(requires_new: true) do
          CartItem.new(cart: cart, product: @products.first, quantity: "1").save!(validate: false)
        end
      end
      assert_empty ProductInventory.where(product: @products.first)
      assert_empty StockReservation.where(product: @products.first)
    end
    ActsAsTenant.with_tenant(@shops.last) { assert Cart.create!(user: @buyer) }
  end

  test "quantities are exact positive and respect unit minimum and step" do
    ActsAsTenant.with_tenant(@shops.first) do
      cart = Cart.create!(user: @buyer)
      item = cart.cart_items.build(product: @products.first)
      [ nil, "", "0", "-1", "0.49", "0.6", "0.5001", 0.5, "NaN", "1000000000" ].each do |value|
        item.quantity = value
        assert_not item.valid?, "Expected #{value.inspect} to be invalid"
      end
      item.quantity = "1.25"
      assert item.valid?
      piece = Product.create!(name: "Œuf", unit_code: "piece", minimum_quantity: 1, quantity_step: 1)
      item.product = piece
      item.quantity = "1.5"
      assert_not item.valid?
      item.quantity = 2
      assert item.valid?
    end
  end

  test "tenant scoping and composite foreign keys prevent cross shop lines" do
    cart, item = ActsAsTenant.with_tenant(@shops.first) do
      cart = Cart.create!(user: @buyer)
      [ cart, cart.cart_items.create!(product: @products.first, quantity: "1") ]
    end
    other_cart, other_item = ActsAsTenant.with_tenant(@shops.last) do
      second_cart = Cart.create!(user: @buyer)
      [ second_cart, second_cart.cart_items.create!(product: @products.last, quantity: "1") ]
    end
    ActsAsTenant.with_tenant(@shops.first) do
      assert_equal [ cart.id ], Cart.where(user: @buyer).pluck(:id)
      assert_equal [ item.id ], CartItem.pluck(:id)
      assert_nil CartItem.find_by(id: other_item.id)
      wrong_product = CartItem.new(cart: cart, product: @products.last, quantity: "1")
      assert_not wrong_product.valid?
      assert_raises(ActiveRecord::InvalidForeignKey) do
        CartItem.transaction(requires_new: true) { wrong_product.save!(validate: false) }
      end
      wrong_cart = CartItem.new(cart: other_cart, product: @products.first, quantity: "1")
      assert_not wrong_cart.valid?
      assert_raises(ActiveRecord::InvalidForeignKey) do
        CartItem.transaction(requires_new: true) { wrong_cart.save!(validate: false) }
      end
    end
  end

  test "database rejects invalid or inexact quantities even without validations" do
    ActsAsTenant.with_tenant(@shops.first) do
      cart = Cart.create!(user: @buyer)
      item = cart.cart_items.create!(product: @products.first, quantity: "1")
      [ "0", "-1", "NaN", "Infinity", "0.5001", "1000000000" ].each do |quantity|
        assert_raises(ActiveRecord::StatementInvalid) do
          CartItem.transaction(requires_new: true) do
            CartItem.where(id: item.id).update_all(quantity: Arel.sql("'#{quantity}'::numeric"))
          end
        end
      end
    end
  end

  test "account closure removes all its carts and lines but not another user's cart" do
    carts = create_carts_for(@buyer)
    survivor = create_carts_for(@other_buyer).first
    ActsAsTenant.with_tenant(@shops.first) do
      assert_equal :invalid_password, AccountClosure.call(user: @buyer, password: "wrong")
      assert_equal :closed, AccountClosure.call(user: @buyer, password: "password")
    end
    ActsAsTenant.without_tenant do
      assert_empty Cart.where(id: carts.map(&:id))
      assert_empty CartItem.where(cart_id: carts.map(&:id))
      assert Cart.exists?(survivor.id)
      assert CartItem.exists?(cart_id: survivor.id)
      assert_not Cart.new(shop: @shops.first, user: @buyer.reload).valid?
    end
  end

  test "unverified account expiry removes carts at the deadline only" do
    deadline = @buyer.unverified_account_expires_at
    carts = create_carts_for(@buyer)
    survivor = create_carts_for(@other_buyer).first
    PurgeUnverifiedAccountsJob.perform_now(at: deadline - 1.second)
    ActsAsTenant.without_tenant { assert_equal 2, Cart.where(id: carts.map(&:id)).count }
    @other_buyer.update!(email_verified_at: Time.current, unverified_account_expires_at: nil)
    PurgeUnverifiedAccountsJob.perform_now(at: deadline)
    ActsAsTenant.without_tenant do
      assert_not User.exists?(@buyer.id)
      assert_empty Cart.where(id: carts.map(&:id))
      assert_empty CartItem.where(cart_id: carts.map(&:id))
      assert Cart.exists?(survivor.id)
      assert CartItem.exists?(cart_id: survivor.id)
    end
  end

  private
    def create_carts_for(user)
      @shops.zip(@products).map do |shop, product|
        ActsAsTenant.with_tenant(shop) do
          cart = Cart.create!(user: user)
          cart.cart_items.create!(product: product, quantity: "1")
          cart
        end
      end
    end
end

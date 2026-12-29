require "test_helper"

class HomeControllerTest < ActionDispatch::IntegrationTest
  test "root is public, localized, and uses the shared component" do
    get root_path

    assert_response :success
    assert_select "html[lang=fr]"
    assert_select "nav[aria-label='Navigation principale']"
    assert_select "header.bg-emerald-900"
    assert_select "h1", "Le meilleur de nos fermes, près de chez vous."
    assert_select "a[href='#{new_session_path}']", text: "Se connecter"
    assert_includes response.headers.fetch("Content-Security-Policy"), "object-src 'none'"
    assert_match(/nonce-[A-Za-z0-9+\/=]+/, response.headers.fetch("Content-Security-Policy"))

    get new_session_path
    assert_select "header.bg-emerald-900", count: 0
  end

  test "signed-in users see the account navigation" do
    sign_in_as(users(:one))

    get root_path

    assert_response :success
    assert_select "nav", text: /one@example.com/
    assert_select "form[action='#{session_path}']"
  end

  test "home shows only public products, shops and clean media" do
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme publique",
      city: "Albi", contact_email: "private@example.test")
    ActsAsTenant.with_tenant(shop) do
      product = Product.create!(name: "Pomme visible", category: "Fruits", published: true)
      Product.create!(name: "Brouillon privé", published: false)
      Product.create!(name: "Produit suspendu", published: true).update!(moderation_status: "suspended")
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("synthetic image"), filename: "image.png",
        content_type: "image/png", identify: false)
      image = ShopMedia.create!(shop: shop, product: product, kind: "product_image",
        alt_text: "Pomme", blob: blob, scan_status: "clean")
      logo_blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("synthetic logo"), filename: "logo.png",
        content_type: "image/png", identify: false)
      logo = ShopMedia.create!(shop: shop, kind: "logo", alt_text: "Logo de la ferme",
        blob: logo_blob, scan_status: "clean")
      photo_blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("synthetic photo"), filename: "photo.png",
        content_type: "image/png", identify: false)
      photo = ShopMedia.create!(shop: shop, kind: "shop_photo", alt_text: "Photo de la boutique",
        blob: photo_blob, scan_status: "clean")

      get root_path

      assert_response :success
      assert_select "a[href='#{catalog_product_path(product)}']", text: "Pomme visible"
      assert_select "a[href='#{catalog_shop_path(shop)}']", text: "Ferme publique"
      assert_select "img[src='#{shop_medium_path(image)}'][alt='Pomme']"
      assert_select "img[src='#{shop_medium_path(logo)}'][alt='Logo de la ferme']"
      assert_select "img[src='#{shop_medium_path(logo)}'][alt='']"
      assert_select "header a[href='#{catalog_shop_path(shop)}'] img[src='#{shop_medium_path(logo)}']"
      assert_select "img[src='#{shop_medium_path(photo)}'][alt='Photo de la boutique']"
      assert_select "img[src='#{shop_medium_path(photo)}'][alt='']"
      assert_no_match(/Brouillon privé|Produit suspendu|private@example\.test/, response.body)

      image.update!(scan_status: "pending")
      logo.update!(scan_status: "pending")
      photo.update!(scan_status: "pending")
      get root_path
      assert_select "img[src='#{shop_medium_path(image)}']", count: 0
      assert_select "img[src='#{shop_medium_path(logo)}']", count: 0
      assert_select "header a[href='#{catalog_shop_path(shop)}'] img", count: 0
      assert_select "img[src='#{shop_medium_path(photo)}']", count: 0
    end

    shop.update!(closed_at: Time.current)
    get root_path
    assert_no_match(/Pomme visible|Ferme publique/, response.body)
  end

  test "search form uses the public catalog without exposing a group search" do
    get root_path

    assert_select "header form[role=search][method=get][action='#{catalog_products_path}'] input[name=q][maxlength='200']"
    assert_select "header form[role=search] label[for=q]", text: I18n.t("catalog.search")
    assert_select "form[role=search][action='#{catalog_local_search_path}']" do
      assert_select "input[name=mode][value=manual]"
      assert_select "input[name=city][required]"
      assert_select "input[name=radius][value='25']"
    end
    assert_select "a[href='#{new_catalog_local_search_path}']"
    assert_select "form[action='#{groups_path}']", count: 0
  end

  test "product favorite controls use only the current user's favorites" do
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme publique", city: "Albi")
    product = ActsAsTenant.with_tenant(shop) do
      item = Product.create!(name: "Pomme", published: true)
      ProductFavorite.create!(user: seller, shop: shop, product: item)
      item
    end

    get root_path
    assert_select "form[action='#{catalog_product_favorite_path(product)}']", count: 0

    sign_in_as(users(:two))
    get root_path
    assert_select "form[action='#{catalog_product_favorite_path(product)}']" do
      assert_select "button[aria-label='Ajouter Pomme aux favoris']"
      assert_select "input[name=_method][value=delete]", count: 0
    end

    post catalog_product_favorite_path(product)
    get root_path
    assert_select "form[action='#{catalog_product_favorite_path(product)}']" do
      assert_select "button[aria-label='Retirer Pomme des favoris']"
      assert_select "input[name=_method][value=delete]"
    end

    delete catalog_product_favorite_path(product)
    get root_path
    assert_select "form[action='#{catalog_product_favorite_path(product)}'] button[aria-label='Ajouter Pomme aux favoris']"
    ActsAsTenant.with_tenant(shop) do
      assert ProductFavorite.exists?(user: seller, product: product)
    end
  end

  test "public cards show the individual price and use the existing cart checks" do
    seller = users(:one)
    seller.update!(seller: true)
    application = SellerApplication.create!(user: seller, status: "accepted")
    shop = Shop.create!(user: seller, seller_application: application, name: "Ferme publique", city: "Albi")
    product, unavailable, unconfigured = ActsAsTenant.with_tenant(shop) do
      item = Product.create!(name: "Pommes", published: true, unit_code: "kg", minimum_quantity: "0.5", quantity_step: "0.25")
      item.price_rules.create!(shop: shop, created_by: seller, price_cents: 250)
      item.price_rules.create!(shop: shop, created_by: seller, customer_type: "individual", minimum_quantity: "0.5", price_cents: 150)
      item.price_rules.create!(shop: shop, created_by: seller, customer_type: "individual", minimum_quantity: "0.75", price_cents: 120)
      item.price_rules.create!(shop: shop, created_by: seller, customer_type: "professional", price_cents: 77)
      item.price_rules.create!(shop: shop, created_by: seller, customer_type: "individual", price_cents: 10, superseded_at: Time.current)
      unavailable = Product.create!(name: "Poires", published: true, available: false, unit_code: "kg", minimum_quantity: "1", quantity_step: "1")
      unavailable.price_rules.create!(shop: shop, created_by: seller, price_cents: 400)
      unconfigured = Product.create!(name: "Noix", published: true)
      [ item, unavailable, unconfigured ]
    end
    other_seller = User.create!(email_address: "other-seller@example.test", password_digest: seller.password_digest, seller: true)
    other_application = SellerApplication.create!(user: other_seller, status: "accepted")
    other_shop = Shop.create!(user: other_seller, seller_application: other_application, name: "Autre ferme")
    ActsAsTenant.with_tenant(other_shop) do
      item = Product.create!(name: "Abricots", published: true, unit_code: "kg", minimum_quantity: "1", quantity_step: "1")
      item.price_rules.create!(shop: other_shop, created_by: other_seller, price_cents: 880)
    end

    queries = []
    subscriber = ->(_name, _start, _finish, _id, payload) {
      queries << payload[:sql] if payload[:sql].match?(/\ASELECT .* FROM "product_price_rules"/i)
    }
    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get root_path }
    assert_response :success
    assert_equal 1, queries.size
    assert_select "article", text: /Pommes/ do
      assert_select "dt", text: I18n.t("products.prices.individual")
      assert_select "dd", text: /#{Regexp.escape(Money.new(150, "EUR").format)}/
      assert_select "dd", text: ExactQuantity.format(product.minimum_quantity)
      assert_select "dd", text: ExactQuantity.format(product.quantity_step)
      assert_select "form[action='#{catalog_product_cart_item_path(product)}']", count: 0
    end
    assert_select "article", text: /Abricots/ do
      assert_select "dd", text: /#{Regexp.escape(Money.new(880, "EUR").format)}/
    end

    sign_in_as(users(:two))
    get root_path
    assert_select "form[action='#{catalog_product_cart_item_path(product)}']" do
      assert_select "input[name='cart_item[quantity]'][value='0.5'][required]"
      assert_select "label[for='cart_item_quantity_#{product.id}']", text: "Quantité pour Pommes"
      assert_select "input[type=submit][aria-label='Ajouter au panier : Pommes']"
    end
    assert_select "form[action='#{catalog_product_cart_item_path(unavailable)}']", count: 0
    assert_select "form[action='#{catalog_product_cart_item_path(unconfigured)}']", count: 0
    assert_select "article", text: /Noix/ do
      assert_select "dt", text: I18n.t("products.prices.individual"), count: 0
    end

    post catalog_product_cart_item_path(product), params: { cart_item: { quantity: "0.6" } }
    assert_redirected_to catalog_product_path(product)
    assert_equal I18n.t("cart.invalid_item"), flash[:alert]
    assert_equal 0, ActsAsTenant.with_tenant(shop) { Cart.count }

    post catalog_product_cart_item_path(product), params: { cart_item: { quantity: "0,75" } }
    cart, item = ActsAsTenant.with_tenant(shop) { [ Cart.find_by!(user: users(:two)), CartItem.sole ] }
    assert_redirected_to cart_path(cart)
    assert_equal BigDecimal("0.75"), item.quantity

    ActsAsTenant.with_tenant(shop) { product.update!(available: false) }
    post catalog_product_cart_item_path(product), params: { cart_item: { quantity: "0.5" } }
    assert_redirected_to catalog_product_path(product)
    assert_equal I18n.t("cart.invalid_item"), flash[:alert]
    assert_equal BigDecimal("0.75"), ActsAsTenant.with_tenant(shop) { item.reload.quantity }
  end
end

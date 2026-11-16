require "test_helper"

class ShopsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @seller = users(:one)
    @application = SellerApplication.create!(user: @seller, status: "accepted")
    @seller.update!(seller: true)
    sign_in_as(@seller)
  end

  test "an approved seller creates and edits a private shop without selecting its owner" do
    get shop_path
    assert_response :success
    assert_select "input[name='shop[name]']"

    post shop_path, params: { shop: { name: "Ferme locale", user_id: users(:two).id, seller_application_id: 0 } }
    assert_redirected_to shop_path
    shop = @seller.reload.shop
    assert_equal @application, shop.seller_application
    assert_equal @seller, shop.user
    get shop_path
    assert_response :success
    assert_select "h1", "Ferme locale"
    get edit_shop_path
    assert_response :success

    patch shop_path, params: { shop: { name: "Ferme des collines", user_id: users(:two).id } }
    assert_redirected_to shop_path
    assert_equal "Ferme des collines", shop.reload.name
    assert_equal @seller.id, shop.user_id
  end

  test "a second seller cannot read or change another seller's shop" do
    shop = Shop.create!(user: @seller, seller_application: @application, name: "Ferme privée")
    sign_out
    sign_in_as(users(:two))

    get shop_path
    assert_response :forbidden
    patch shop_path, params: { shop: { name: "Intrusion", id: shop.id } }
    assert_response :not_found
    assert_equal "Ferme privée", shop.reload.name
  end

  test "a different approved seller only sees and edits their own shop" do
    shop = Shop.create!(user: @seller, seller_application: @application, name: "Ferme privée")
    other = users(:two)
    application = SellerApplication.create!(user: other, status: "accepted")
    other.update!(seller: true)
    own_shop = Shop.create!(user: other, seller_application: application, name: "Autre ferme")
    sign_out
    sign_in_as(other)

    get shop_path, params: { id: shop.id }
    assert_response :success
    assert_select "h1", "Autre ferme"
    patch shop_path, params: { id: shop.id, shop: { name: "Ferme modifiée" } }
    assert_redirected_to shop_path
    assert_equal "Ferme privée", shop.reload.name
    assert_equal "Ferme modifiée", own_shop.reload.name
  end

  test "a seller without an accepted application cannot create a shop" do
    @application.update!(status: "rejected")
    post shop_path, params: { shop: { name: "Ferme" } }
    assert_response :forbidden
    assert_nil @seller.reload.shop
  end

  test "a seller cannot create a second shop" do
    Shop.create!(user: @seller, seller_application: @application, name: "Première")
    post shop_path, params: { shop: { name: "Deuxième" } }
    assert_response :forbidden
    assert_equal 1, Shop.where(user: @seller).count
  end

  test "invalid details display errors without creating a shop" do
    post shop_path, params: { shop: { name: "", contact_email: "not-an-address" } }
    assert_response :unprocessable_entity
    assert_select "[role=alert]"
    assert_nil @seller.reload.shop
  end

  test "closing a shop requires the owner's password and starts retention at actual closure" do
    shop = Shop.create!(user: @seller, seller_application: @application, name: "Ferme")
    version = @application.versions.create!
    document = version.documents.create!(
      requirement_name: "Justificatif",
      file: { io: StringIO.new("%PDF-1.4\nevidence"), filename: "proof.pdf", content_type: "application/pdf" }
    )
    decision = @application.events.create!(event_type: "accepted", occurred_at: 1.year.ago)

    post close_shop_path, params: { current_password: "wrong" }
    assert_redirected_to shop_path
    assert_nil shop.reload.closed_at
    assert @seller.reload.seller?

    post close_shop_path, params: { current_password: "password" }
    assert_redirected_to shop_path
    assert shop.reload.closed_at
    assert_not @seller.reload.seller?
    assert_equal @seller, @application.events.find_by!(event_type: "shop_closed").actor
    assert_equal shop.closed_at, @application.events.find_by!(event_type: "shop_closed").occurred_at
    get shop_path
    assert_response :success
    assert_select "p", text: I18n.t("shops.closed")
    patch shop_path, params: { shop: { name: "Autre" } }
    assert_response :forbidden

    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: shop.closed_at + 60.months - 1.second) }
    assert SellerApplicationDocument.exists?(document.id)
    perform_enqueued_jobs { RetentionPurgeJob.perform_now(at: shop.closed_at + 60.months) }
    assert_not SellerApplicationDocument.exists?(document.id)
    assert SellerApplicationEvent.exists?(decision.id)
    assert SellerApplication.exists?(@application.id)
  end

  test "a different user cannot close the seller's shop" do
    shop = Shop.create!(user: @seller, seller_application: @application, name: "Ferme")
    sign_out
    sign_in_as(users(:two))

    post close_shop_path, params: { current_password: "password" }
    assert_response :not_found
    assert_nil shop.reload.closed_at
  end
end
